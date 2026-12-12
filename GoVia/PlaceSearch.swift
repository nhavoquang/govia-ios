import CoreLocation
import MapKit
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
            let name = (hit.name?.isEmpty == false ? hit.name! : parts.first) ?? L("Điểm không tên", "Unnamed place")
            let detail = parts.dropFirst().prefix(4).joined(separator: ", ")
            return Place(name: name, detail: detail, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }
    }

    /// Builds a detailed, non-redundant address subtitle from any `CLPlacemark` / `MKPlacemark`
    /// ordered from street number -> street -> ward -> district -> city.
    static func formatAddress(from placemark: CLPlacemark, excluding title: String = "") -> String {
        let street = [placemark.subThoroughfare, placemark.thoroughfare]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let rawParts: [String?] = [
            street.isEmpty ? nil : street,
            placemark.subLocality,
            placemark.subAdministrativeArea,
            placemark.locality,
            placemark.administrativeArea
        ]
        let normTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var out: [String] = []
        for raw in rawParts {
            guard let part = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !part.isEmpty else { continue }
            let low = part.lowercased()
            if !normTitle.isEmpty && low == normTitle { continue }
            if out.contains(where: { $0.lowercased() == low }) { continue }
            out.append(part)
        }
        if !out.isEmpty { return out.joined(separator: ", ") }
        if let mk = placemark as? MKPlacemark, let t = mk.title, !t.isEmpty, t.lowercased() != normTitle {
            return t
        }
        if let n = placemark.name, !n.isEmpty, n.lowercased() != normTitle {
            return n
        }
        return ""
    }

    /// Apple Maps place search (built into iOS, free, no key).
    func searchApple(_ text: String, near: CLLocationCoordinate2D?) async -> [Place] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        if let near {
            request.region = MKCoordinateRegion(center: near, latitudinalMeters: 40_000, longitudinalMeters: 40_000)
        }
        guard let response = try? await MKLocalSearch(request: request).start() else { return [] }
        return response.mapItems.prefix(8).map { item in
            let title = item.name ?? text
            let detail = Self.formatAddress(from: item.placemark, excluding: title)
            return Place(name: title, detail: detail, coordinate: item.placemark.coordinate)
        }
    }

    /// Tries each query with Apple, Photon and Nominatim until something is found near `near`.
    /// Hits more than `maxKm` from `near` are ignored (a shared café in Đà Nẵng is not one in Hà Nội).
    func searchCascade(_ queries: [String], near: CLLocationCoordinate2D?, maxKm: Double = 60) async -> [Place] {
        func nearby(_ places: [Place]) -> [Place] {
            guard let near else { return places }
            let here = CLLocation(latitude: near.latitude, longitude: near.longitude)
            func km(_ p: Place) -> Double {
                CLLocation(latitude: p.coordinate.latitude, longitude: p.coordinate.longitude).distance(from: here) / 1000
            }
            return places.filter { km($0) <= maxKm }.sorted { km($0) < km($1) }
        }
        for query in queries {
            // Apple's place search knows many shops and cafés that OpenStreetMap does not.
            let apple = nearby(await searchApple(query, near: near))
            if !apple.isEmpty { return apple }
            let offline = nearby(await OfflinePlaces.shared.search(query, near: near))
            if !offline.isEmpty { return offline }
            let photon = nearby((try? await search(query, near: near)) ?? [])
            if !photon.isEmpty { return photon }
            let nominatim = nearby((try? await searchNominatim(query, near: near)) ?? [])
            if !nominatim.isEmpty { return nominatim }
        }
        return []
    }

    static func parse(_ data: Data) throws -> [Place] {
        let response = try JSONDecoder().decode(PhotonResponse.self, from: data)
        return response.features.compactMap { feature in
            guard feature.geometry.coordinates.count >= 2 else { return nil }
            let p = feature.properties
            let street = [p.housenumber, p.street].compactMap { $0 }.joined(separator: " ")
            let name = p.name ?? (street.isEmpty ? L("Điểm không tên", "Unnamed place") : street)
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
