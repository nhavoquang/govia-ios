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
        /// Nil for a place from the downloaded place file (OfflinePlaces), which already has its position.
        fileprivate let completion: MKLocalSearchCompletion?
    }

    @Published private(set) var suggestions: [Suggestion] = []
    /// Apple's suggestions and the downloaded place file's, joined into `suggestions` by `publish`.
    private var appleSuggestions: [Suggestion] = []
    private var offlineSuggestions: [Suggestion] = []
    private var offlineTask: Task<Void, Never>?

    private let completer = MKLocalSearchCompleter()
    private var enrichTask: Task<Void, Never>?
    private var generation = 0
    private var lastNear: CLLocationCoordinate2D?
    private var cache: [String: (subtitle: String, coord: CLLocationCoordinate2D)] = [:]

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
        lastNear = near
        if let near {
            completer.region = MKCoordinateRegion(center: near, latitudinalMeters: 50_000, longitudinalMeters: 50_000)
        }
        completer.queryFragment = query
        offlineTask?.cancel()
        offlineTask = Task { [weak self] in
            let found = await OfflinePlaces.shared.search(query, near: near, limit: 4)
            guard let self, !Task.isCancelled else { return }
            self.offlineSuggestions = found.map {
                Suggestion(title: $0.name, subtitle: $0.detail, coordinate: $0.coordinate, completion: nil)
            }
            self.publish()
        }
    }

    /// Places from the place file first (Apple often lacks small Vietnamese shops), then Apple's; at most 8,
    /// a title Apple also has listed once.
    private func publish() {
        let offlineTitles = Set(offlineSuggestions.map { OfflinePlaces.fold($0.title) })
        let apple = appleSuggestions.filter { !offlineTitles.contains(OfflinePlaces.fold($0.title)) }
        var all: [SearchCompleter.Suggestion] = Array(offlineSuggestions.prefix(3))
        all += apple
        all += offlineSuggestions.dropFirst(3)
        suggestions = Array(all.prefix(8))
    }

    func clear() {
        enrichTask?.cancel()
        enrichTask = nil
        generation += 1
        completer.cancel()
        offlineTask?.cancel()
        appleSuggestions = []
        offlineSuggestions = []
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
        if let coord = suggestion.coordinate, !suggestion.subtitle.isEmpty || suggestion.completion == nil {
            return Place(name: suggestion.title, detail: suggestion.subtitle, coordinate: coord)
        }
        guard let completion = suggestion.completion else { return nil }
        let request = MKLocalSearch.Request(completion: completion)
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
        let title = item.name ?? suggestion.title
        let formatted = PlaceSearch.formatAddress(from: item.placemark, excluding: title)
        let detail = formatted.isEmpty ? suggestion.subtitle : formatted
        return Place(name: title, detail: detail, coordinate: item.placemark.coordinate)
    }

    /// Auto-enriches suggestions whose Apple completion subtitle is empty or a generic placeholder:
    /// 1) MKLocalSearch(completion:) -> 2) MKLocalSearch(naturalLanguageQuery:) -> 3) CLGeocoder reverse-geocode.
    private func enrichMissingSubtitles(for items: [Suggestion], gen: Int) {
        enrichTask?.cancel()
        let targets = items.prefix(6).filter { $0.completion != nil && ($0.subtitle.isEmpty || $0.coordinate == nil) }
        guard !targets.isEmpty else { return }
        let region = completer.region
        let near = lastNear
        enrichTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            for target in targets {
                if Task.isCancelled { return }
                var mapItem: MKMapItem?
                if let completion = target.completion,
                   let r1 = try? await MKLocalSearch(request: MKLocalSearch.Request(completion: completion)).start() {
                    mapItem = r1.mapItems.first
                }
                if mapItem == nil {
                    let qReq = MKLocalSearch.Request()
                    qReq.naturalLanguageQuery = target.title
                    if near != nil { qReq.region = region }
                    if let r2 = try? await MKLocalSearch(request: qReq).start() {
                        mapItem = r2.mapItems.first
                    }
                }
                guard let item = mapItem else { continue }
                if Task.isCancelled { return }
                let coord = item.placemark.coordinate
                var addr = PlaceSearch.formatAddress(from: item.placemark, excluding: target.title)
                if addr.isEmpty {
                    let loc = CLLocation(latitude: coord.latitude, longitude: coord.longitude)
                    if let geo = try? await CLGeocoder().reverseGeocodeLocation(loc).first {
                        addr = PlaceSearch.formatAddress(from: geo, excluding: target.title)
                    }
                }
                if Task.isCancelled { return }
                guard let self, self.generation == gen else { return }
                if !addr.isEmpty {
                    self.cache[target.title.lowercased()] = (addr, coord)
                }
                if let idx = self.suggestions.firstIndex(where: { $0.id == target.id }) {
                    if !addr.isEmpty { self.suggestions[idx].subtitle = addr }
                    self.suggestions[idx].coordinate = coord
                }
                if let idx = self.appleSuggestions.firstIndex(where: { $0.id == target.id }) {
                    if !addr.isEmpty { self.appleSuggestions[idx].subtitle = addr }
                    self.appleSuggestions[idx].coordinate = coord
                }
            }
        }
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        let raw = completer.results.prefix(8).map {
            Suggestion(title: $0.title,
                       subtitle: Self.cleanSubtitle($0.subtitle, title: $0.title),
                       completion: $0)
        }
        Task { @MainActor in
            self.generation += 1
            let gen = self.generation
            let list: [Suggestion] = raw.map { item in
                var s = item
                if let hit = self.cache[s.title.lowercased()] {
                    if s.subtitle.isEmpty { s.subtitle = hit.subtitle }
                    if s.coordinate == nil { s.coordinate = hit.coord }
                }
                return s
            }
            self.appleSuggestions = list
            self.publish()
            self.enrichMissingSubtitles(for: list, gen: gen)
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        Task { @MainActor in
            self.appleSuggestions = []
            self.publish()
        }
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
