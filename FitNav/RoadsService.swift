import CoreLocation
import Foundation

struct RoadLine {
    var major: Bool
    var name: String?
    var points: [CLLocationCoordinate2D]
}

/// Fetches the roads around a route from OpenStreetMap (Overpass API), so the watch can draw
/// a small vector map. Data © OpenStreetMap contributors, ODbL.
struct RoadsService {
    var endpoint = URL(string: "https://overpass-api.de/api/interpreter")!

    static let majorTypes: Set<String> = [
        "motorway", "trunk", "primary", "secondary", "tertiary",
        "motorway_link", "trunk_link", "primary_link", "secondary_link", "tertiary_link",
    ]

    /// Roads within `radius` metres of the (already simplified) route line.
    func roads(along route: [CLLocationCoordinate2D], radius: Int = 150) async throws -> [RoadLine] {
        guard !route.isEmpty else { return [] }
        let line = Self.thin(route, maxPoints: 120)
            .map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }
            .joined(separator: ",")
        let types = "motorway|trunk|primary|secondary|tertiary|unclassified|residential|living_street|pedestrian|service|footway|cycleway|motorway_link|trunk_link|primary_link|secondary_link|tertiary_link"
        let query = """
        [out:json][timeout:25];
        way["highway"~"^(\(types))$"](around:\(radius),\(line));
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
        request.timeoutInterval = 30

        let (data, _) = try await URLSession.shared.data(for: request)
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> [RoadLine] {
        let response = try JSONDecoder().decode(OverpassResponse.self, from: data)
        return response.elements.compactMap { element in
            guard let geometry = element.geometry, geometry.count >= 2 else { return nil }
            let highway = element.tags?["highway"] ?? ""
            return RoadLine(major: majorTypes.contains(highway),
                            name: element.tags?["name"],
                            points: geometry.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) })
        }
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
        let tags: [String: String]?
        let geometry: [Point]?
    }

    struct Point: Decodable {
        let lat: Double
        let lon: Double
    }
}
