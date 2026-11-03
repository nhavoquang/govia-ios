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

    /// Nominatim (OpenStreetMap's own geocoder): slower, but finds some Vietnamese places Photon misses.
    func searchNominatim(_ text: String, near: CLLocationCoordinate2D?) async throws -> [Place] {
        var components = URLComponents(string: "https://nominatim.openstreetmap.org/search")!
        var items = [URLQueryItem(name: "q", value: text),
                     URLQueryItem(name: "format", value: "jsonv2"),
                     URLQueryItem(name: "limit", value: "8"),
                     URLQueryItem(name: "accept-language", value: "vi")]
        if let near {
            // Prefer (not restrict to) an area of about 50 km around `near`.
            let d = 0.25
            items.append(URLQueryItem(name: "viewbox", value: String(format: "%.4f,%.4f,%.4f,%.4f",
                near.longitude - d, near.latitude + d, near.longitude + d, near.latitude - d)))
        }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        let (data, _) = try await URLSession.shared.data(for: request)
        let hits = try JSONDecoder().decode([NominatimHit].self, from: data)
        return hits.compactMap { hit in
            guard let lat = Double(hit.lat), let lon = Double(hit.lon) else { return nil }
            let parts = hit.display_name.components(separatedBy: ", ")
            let name = (hit.name?.isEmpty == false ? hit.name! : parts.first) ?? "Điểm không tên"
            let detail = parts.dropFirst().prefix(4).joined(separator: ", ")
            return Place(name: name, detail: detail, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }
    }

    /// Tries each query (Photon, then Nominatim) until something is found; nearest to `near` first.
    func searchCascade(_ queries: [String], near: CLLocationCoordinate2D?) async -> [Place] {
        for query in queries {
            var found = (try? await search(query, near: near)) ?? []
            if found.isEmpty {
                found = (try? await searchNominatim(query, near: near)) ?? []
            }
            if !found.isEmpty {
                guard let near else { return found }
                let here = CLLocation(latitude: near.latitude, longitude: near.longitude)
                return found.sorted {
                    CLLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude).distance(from: here)
                        < CLLocation(latitude: $1.coordinate.latitude, longitude: $1.coordinate.longitude).distance(from: here)
                }
            }
        }
        return []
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

private struct NominatimHit: Decodable {
    let lat: String
    let lon: String
    let name: String?
    let display_name: String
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
