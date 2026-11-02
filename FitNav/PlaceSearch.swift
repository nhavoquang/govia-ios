import CoreLocation
import Foundation

struct Place: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var detail: String
    var coordinate: CLLocationCoordinate2D

    static func == (a: Place, b: Place) -> Bool { a.id == b.id }
}

/// Address and place search using Photon (open source, OpenStreetMap data, free for fair use).
struct PlaceSearch {
    var baseURL = URL(string: "https://photon.komoot.io/api/")!

    func search(_ text: String, near: CLLocationCoordinate2D?) async throws -> [Place] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "8")]
        if let near {
            items.append(URLQueryItem(name: "lat", value: String(format: "%.5f", near.latitude)))
            items.append(URLQueryItem(name: "lon", value: String(format: "%.5f", near.longitude)))
        }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, _) = try await URLSession.shared.data(for: request)
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws -> [Place] {
        let response = try JSONDecoder().decode(PhotonResponse.self, from: data)
        return response.features.compactMap { feature in
            guard feature.geometry.coordinates.count >= 2 else { return nil }
            let p = feature.properties
            let street = [p.housenumber, p.street].compactMap { $0 }.joined(separator: " ")
            let name = p.name ?? (street.isEmpty ? "Điểm không tên" : street)
            let detail = [street == name ? nil : street, p.district, p.city, p.country]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            return Place(name: name,
                         detail: detail,
                         coordinate: CLLocationCoordinate2D(latitude: feature.geometry.coordinates[1],
                                                            longitude: feature.geometry.coordinates[0]))
        }
    }
}

private struct PhotonResponse: Decodable {
    let features: [Feature]

    struct Feature: Decodable {
        let geometry: Geometry
        let properties: Properties
    }

    struct Geometry: Decodable {
        let coordinates: [Double]
    }

    struct Properties: Decodable {
        let name: String?
        let street: String?
        let housenumber: String?
        let district: String?
        let city: String?
        let country: String?
    }
}
