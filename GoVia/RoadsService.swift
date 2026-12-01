import CoreLocation
import Foundation

struct RoadLine {
    /// 0 service/minor, 1 residential, 2 secondary/tertiary, 3 primary/trunk/motorway.
    var cls: Int
    var name: String?
    var points: [CLLocationCoordinate2D]
    /// Speed limit in km/h from the OSM `maxspeed` tag, when it is a plain number.
    var maxspeed: Int? = nil
    var major: Bool { cls >= 2 }
}

/// A river or lake outline (closed ring).
struct WaterArea {
    var points: [CLLocationCoordinate2D]
}

/// A named point drawn as a small label: an area name (phường, khu) or a landmark.
struct MapPlace {
    /// "a" area, "h" hospital, "f" fuel, "s" school, "m" market, "p" park, "l" landmark.
    var kind: String
    var name: String
    var location: CLLocationCoordinate2D
}

struct MapFeatures {
    var roads: [RoadLine] = []
    var water: [WaterArea] = []
    /// Parks, grass and woods (closed rings).
    var green: [WaterArea] = []
    var places: [MapPlace] = []
}

/// Fetches the roads around a route from OpenStreetMap (Overpass API), so the watch can draw
/// a small vector map. Data © OpenStreetMap contributors, ODbL.
struct RoadsService {
    /// Public Overpass servers, tried in turn: each is rate limited and may answer 429/504 when busy.
    var endpoints = [URL(string: "https://overpass-api.de/api/interpreter")!,
                     URL(string: "https://overpass.private.coffee/api/interpreter")!,
                     URL(string: "https://overpass.kumi.systems/api/interpreter")!]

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
          way["leisure"~"^(park|garden|pitch)$"](around:200,\(line));
          way["landuse"~"^(grass|forest|recreation_ground|village_green|meadow)$"](around:200,\(line));
          way["natural"="wood"](around:200,\(line));
          node["place"~"^(suburb|quarter|neighbourhood)$"]["name"](around:700,\(line));
          nwr["amenity"~"^(hospital|fuel|school|university|marketplace)$"]["name"](around:150,\(line));
          nwr["tourism"~"^(attraction|museum)$"]["name"](around:150,\(line));
        );
        out geom;
        """

        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._*")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        var lastError: Error = URLError(.cannotLoadFromNetwork)
        for endpoint in endpoints {
            do {
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                request.httpBody = Data(("data=" + encoded).utf8)
                request.timeoutInterval = 25
                let (data, response) = try await URLSession.shared.data(for: request)
                // A busy server answers 429/504 with an HTML page: treat that as a failure and try the next one.
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "\(endpoint.host ?? "overpass") HTTP \(http.statusCode)"])
                }
                return try Self.parse(data)
            } catch {
                lastError = error
                if Task.isCancelled { throw error }
            }
        }
        throw lastError
    }

    /// "50" → 50, "50 mph" → 80; "VN:urban", "none", "signals"... → nil.
    static func parseMaxspeed(_ raw: String?) -> Int? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let first = raw.split(separator: ";").first.map(String.init) ?? raw
        let digits = first.prefix { $0.isNumber }
        guard let value = Int(digits), value >= 5, value <= 150 else { return nil }
        if first.lowercased().contains("mph") { return Int((Double(value) * 1.609).rounded()) }
        return value
    }

    static func placeKind(_ tags: [String: String]) -> String? {
        if tags["place"] != nil { return "a" }
        switch tags["amenity"] {
        case "hospital": return "h"
        case "fuel": return "f"
        case "school", "university": return "s"
        case "marketplace": return "m"
        default: break
        }
        if tags["tourism"] != nil { return "l" }
        return nil
    }

    static func isGreen(_ tags: [String: String]) -> Bool {
        tags["leisure"] != nil || tags["landuse"] != nil || tags["natural"] == "wood"
    }

    static func parse(_ data: Data) throws -> MapFeatures {
        let response = try JSONDecoder().decode(OverpassResponse.self, from: data)
        var result = MapFeatures()
        for element in response.elements {
            let tags = element.tags ?? [:]
            // Named points (and the centre of named areas such as hospitals and markets).
            if let kind = placeKind(tags), let name = tags["name"], !name.isEmpty {
                let point = element.lat.flatMap { lat in element.lon.map { CLLocationCoordinate2D(latitude: lat, longitude: $0) } }
                    ?? element.centre
                if let point { result.places.append(MapPlace(kind: kind, name: name, location: point)) }
                if element.type == "node" { continue }
            }
            if let highway = tags["highway"], element.type == "way" {
                guard let geometry = element.geometry, geometry.count >= 2 else { continue }
                result.roads.append(RoadLine(cls: roadClass(highway),
                                             name: tags["name"],
                                             points: geometry.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) },
                                             maxspeed: parseMaxspeed(tags["maxspeed"])))
            } else if element.type == "way", isGreen(tags) {
                guard let geometry = element.geometry, geometry.count >= 4 else { continue }
                result.green.append(WaterArea(points: geometry.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }))
                if tags["leisure"] == "park", let name = tags["name"], !name.isEmpty, let c = element.centre {
                    result.places.append(MapPlace(kind: "p", name: name, location: c))
                }
            } else if element.type == "way", tags["natural"] == "water" || tags["waterway"] == "riverbank" {
                guard let geometry = element.geometry, geometry.count >= 4 else { continue }
                result.water.append(WaterArea(points: geometry.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }))
            } else if element.type == "relation", tags["natural"] == "water" {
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
        let lat: Double?
        let lon: Double?
        let bounds: Bounds?

        /// Middle of the bounding box `out geom` gives for ways and relations.
        var centre: CLLocationCoordinate2D? {
            guard let b = bounds else { return nil }
            return CLLocationCoordinate2D(latitude: (b.minlat + b.maxlat) / 2, longitude: (b.minlon + b.maxlon) / 2)
        }
    }

    struct Bounds: Decodable {
        let minlat: Double
        let minlon: Double
        let maxlat: Double
        let maxlon: Double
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
