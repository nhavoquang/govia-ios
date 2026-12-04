import CoreLocation
import Foundation
import MapKit

/// Live suggestions while typing, from Apple's search completer (built for autocomplete, free, no key).
@MainActor
final class SearchCompleter: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    struct Suggestion: Identifiable {
        let id = UUID()
        let title: String
        var subtitle: String
        var coordinate: CLLocationCoordinate2D? = nil
        fileprivate let completion: MKLocalSearchCompletion
    }

    @Published private(set) var suggestions: [Suggestion] = []

    private let completer = MKLocalSearchCompleter()
    private var enrichTask: Task<Void, Never>?
    private var generation = 0

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.pointOfInterest, .address]
    }

    func update(_ text: String, near: CLLocationCoordinate2D?) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2, !SharedLink.looksShared(query) else {
            clear()
            return
        }
        if let near {
            completer.region = MKCoordinateRegion(center: near, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        completer.queryFragment = query
    }

    func clear() {
        enrichTask?.cancel()
        enrichTask = nil
        generation += 1
        completer.cancel()
        suggestions = []
    }

    /// Strips meaningless Apple Maps placeholder subtitles like "Search Nearby" / "Tìm kiếm gần đây".
    nonisolated private static func cleanSubtitle(_ raw: String, title: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let low = trimmed.lowercased()
        let placeholders = ["search nearby", "tìm kiếm gần đây", "tim kiem gan day", "nearby", "gần đây", "gan day"]
        if placeholders.contains(low) || low == title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            return ""
        }
        return trimmed
    }

    /// Turns a suggestion into a place with coordinates.
    func resolve(_ suggestion: Suggestion) async -> Place? {
        if let coord = suggestion.coordinate, !suggestion.subtitle.isEmpty {
            return Place(name: suggestion.title, detail: suggestion.subtitle, coordinate: coord)
        }
        let request = MKLocalSearch.Request(completion: suggestion.completion)
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        let title = item.name ?? suggestion.title
        let formatted = PlaceSearch.formatAddress(from: item.placemark, excluding: title)
        let detail = formatted.isEmpty ? suggestion.subtitle : formatted
        return Place(name: title, detail: detail, coordinate: item.placemark.coordinate)
    }

    /// Auto-enriches suggestions whose Apple completion subtitle is empty or a generic placeholder
    /// (e.g. "Dong Da Market" -> "42 Lương Ngọc Quyến, Thuận Phước, Hải Châu, Đà Nẵng").
    private func enrichMissingSubtitles(for items: [Suggestion], gen: Int) {
        enrichTask?.cancel()
        let targets = items.prefix(5).filter { $0.subtitle.isEmpty }
        guard !targets.isEmpty else { return }
        enrichTask = Task { [weak self] in
            for target in targets {
                if Task.isCancelled { return }
                let req = MKLocalSearch.Request(completion: target.completion)
                guard let mapItem = try? await MKLocalSearch(request: req).start().mapItems.first else { continue }
                if Task.isCancelled { return }
                let addr = PlaceSearch.formatAddress(from: mapItem.placemark, excluding: target.title)
                let coord = mapItem.placemark.coordinate
                guard let self, self.generation == gen else { return }
                if let idx = self.suggestions.firstIndex(where: { $0.id == target.id }) {
                    if !addr.isEmpty { self.suggestions[idx].subtitle = addr }
                    self.suggestions[idx].coordinate = coord
                }
            }
        }
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let items = completer.results.prefix(8).map {
            Suggestion(title: $0.title,
                       subtitle: Self.cleanSubtitle($0.subtitle, title: $0.title),
                       completion: $0)
        }
        Task { @MainActor in
            self.generation += 1
            let gen = self.generation
            let list = Array(items)
            self.suggestions = list
            self.enrichMissingSubtitles(for: list, gen: gen)
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in self.suggestions = [] }
    }
}

/// The last places you picked, stored only on this iPhone.
@MainActor
final class RecentPlaces: ObservableObject {
    struct Item: Codable, Identifiable, Equatable {
        var name: String
        var detail: String
        var lat: Double
        var lon: Double
        var id: String { "\(name)|\(String(format: "%.5f,%.5f", lat, lon))" }

        var place: Place {
            Place(name: name, detail: detail, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }
    }

    @Published private(set) var items: [Item] = []

    private let key = "recentPlaces.v1"
    private let limit = 10

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Item].self, from: data) {
            items = saved
        }
    }

    func add(_ place: Place) {
        let item = Item(name: place.name, detail: place.detail,
                        lat: place.coordinate.latitude, lon: place.coordinate.longitude)
        items.removeAll { $0.id == item.id || $0.name == item.name && abs($0.lat - item.lat) < 0.0005 && abs($0.lon - item.lon) < 0.0005 }
        items.insert(item, at: 0)
        if items.count > limit { items = Array(items.prefix(limit)) }
        save()
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func clearAll() {
        items = []
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
