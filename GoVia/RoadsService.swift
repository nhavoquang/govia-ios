import CoreLocation
import Foundation

struct RoadLine {
    /// 0 service/minor, 1 residential, 2 secondary/tertiary, 3 primary/trunk/motorway.
    var cls: Int
    var name: String?
    var points: [CLLocationCoordinate2D]
    var major: Bool { cls >= 2 }
}

/// A river or lake outline (closed ring).
struct WaterArea {
    var points: [CLLocationCoordinate2D]
}

struct MapFeatures {
    var roads: [RoadLine] = []
    var water: [WaterArea] = []
}

/// Fetches the roads around a route from OpenStreetMap (Overpass API), so the watch can draw
/// a small vector map. Data © OpenStreetMap contributors, ODbL.
struct RoadsService {
    var endpoint = URL(string: "https://overpass-api.de/api/interpreter")!

    static func roadClass(_ highway: String) -> Int {
        switch highway {
        case "motorway", "trunk", "primary", "motorway_link", "trunk_link", "primary_link": return 3
        case "secondary", "tertiary", "secondary_link", "tertiary_link": return 2
        case "residential", "unclassified", "living_street": return 1
        default: return 0
        }
    }

    /// Roads within `radius` metres of the route line, plus rivers and lakes near it.
    func features(along route: [CLLocationCoordinate2D], radius: Int = 80) async throws -> MapFeatures {
        guard !route.isEmpty else { return MapFeatures() }
        let line = Self.thin(route, maxPoints: 120)
            .map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }
            .joined(separator: ",")
        let types = "motorway|trunk|primary|secondary|tertiary|unclassified|residential|living_street|service|motorway_link|trunk_link|primary_link|secondary_link|tertiary_link"
        let query = """
        [out:json][timeout:15];
        (
          way["highway"~"^(\(types))$"](around:\(radius),\(line));
          way["natural"="water"](around:250,\(line));
          way["waterway"="riverbank"](around:250,\(line));
          relation["natural"="water"](around:250,\(line));
        );
        out geom;
        """

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        request.httpBody = Data(("data=" + encoded).utf8)
        request.timeoutInterval = 20

        let (data, _) = try await URLSession.shared.data(for: request)
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> MapFeatures {
        let response = try JSONDecoder().decode(OverpassResponse.self, from: data)
        var result = MapFeatures()
        for element in response.elements {
            let tags = element.tags ?? [:]
            if let highway = tags["highway"], element.type == "way" {
                guard let geometry = element.geometry, geometry.count >= 2 else { continue }
                result.roads.append(RoadLine(cls: roadClass(highway),
                                             name: tags["name"],
                                             points: geometry.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }))
            } else if element.type == "way" {
                guard let geometry = element.geometry, geometry.count >= 4 else { continue }
                result.water.append(WaterArea(points: geometry.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }))
            } else if element.type == "relation" {
                // Multipolygon: join the outer member ways into closed rings.
                let outers = (element.members ?? []).filter { $0.role != "inner" }.compactMap { member -> [CLLocationCoordinate2D]? in
                    guard let g = member.geometry, g.count >= 2 else { return nil }
                    return g.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
                }
                for ring in joinRings(outers) where ring.count >= 4 {
                    result.water.append(WaterArea(points: ring))
                }
            }
        }
        return result
    }

    /// Greedily chains way segments that share end points into rings.
    static func joinRings(_ segments: [[CLLocationCoordinate2D]]) -> [[CLLocationCoordinate2D]] {
        func same(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Bool {
            abs(a.latitude - b.latitude) < 1e-7 && abs(a.longitude - b.longitude) < 1e-7
        }
        var pool = segments
        var rings: [[CLLocationCoordinate2D]] = []
        while !pool.isEmpty {
            var ring = pool.removeFirst()
            var extended = true
            while extended, let last = ring.last, let first = ring.first, !same(first, last) || ring.count < 3 {
                extended = false
                for i in pool.indices {
                    let seg = pool[i]
                    if same(seg.first!, last) {
                        ring += seg.dropFirst(); pool.remove(at: i); extended = true; break
                    } else if same(seg.last!, last) {
                        ring += seg.reversed().dropFirst(); pool.remove(at: i); extended = true; break
                    }
                }
            }
            rings.append(ring)
        }
        return rings
    }

    /// Keeps at most `maxPoints` evenly spaced points so the Overpass query stays short.
    static func thin(_ points: [CLLocationCoordinate2D], maxPoints: Int) -> [CLLocationCoordinate2D] {
        guard points.count > maxPoints, maxPoints >= 2 else { return points }
        var result: [CLLocationCoordinate2D] = []
        let step = Double(points.count - 1) / Double(maxPoints - 1)
        for i in 0..<maxPoints {
            result.append(points[Int((Double(i) * step).rounded())])
        }
        return result
    }
}

private struct OverpassResponse: Decodable {
    let elements: [Element]

    struct Element: Decodable {
        let type: String
        let tags: [String: String]?
        let geometry: [Point]?
        let members: [Member]?
    }

    struct Member: Decodable {
        let role: String?
        let geometry: [Point]?
    }

    struct Point: Decodable {
        let lat: Double
        let lon: Double
    }
}
