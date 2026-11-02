import CoreLocation
import Foundation

@MainActor
final class NavModel: ObservableObject {
    /// Used when the phone has no position yet or is far away (for example in the iOS Simulator).
    static let defaultStart = CLLocationCoordinate2D(latitude: 21.0245, longitude: 105.8412)

    @Published var mode: TravelMode = .foot
    @Published var destination: CLLocationCoordinate2D?
    @Published var destinationName = ""
    @Published var route: RouteResult?
    @Published var routeVersion = 0
    @Published var watchRoute: WatchRoute?
    @Published var isRouting = false
    @Published var usedDefaultStart = false
    @Published var errorText: String?

    @Published var searchText = ""
    @Published var results: [Place] = []
    @Published var isSearching = false

    @Published var sendStatus: String?
    @Published var isSending = false

    private let routing = RoutingService()
    private let search = PlaceSearch()
    private let roadsService = RoadsService()
    private let watch: WatchLink = PreviewWatchLink()
    private var routeTask: Task<Void, Never>?
    private var routeCounter = 0

    func runSearch(near: CLLocationCoordinate2D?) {
        let text = searchText
        isSearching = true
        errorText = nil
        Task {
            do {
                results = try await search.search(text, near: near ?? Self.defaultStart)
                if results.isEmpty { errorText = "Không tìm thấy địa điểm nào." }
            } catch {
                errorText = "Không tìm được: \(error.localizedDescription)"
            }
            isSearching = false
        }
    }

    func choose(_ place: Place, from location: CLLocation?) {
        results = []
        searchText = place.name
        setDestination(place.coordinate, name: place.name, from: location)
    }

    func setDestination(_ coordinate: CLLocationCoordinate2D, name: String = "Điểm đã chọn", from location: CLLocation?) {
        destination = coordinate
        destinationName = name
        recalculate(from: location)
    }

    func clear() {
        routeTask?.cancel()
        destination = nil
        destinationName = ""
        route = nil
        watchRoute = nil
        routeVersion += 1
        sendStatus = nil
        errorText = nil
        searchText = ""
        results = []
    }

    func recalculate(from location: CLLocation?) {
        guard let destination else { return }
        let start = startPoint(location, destination: destination)
        let mode = self.mode
        routeTask?.cancel()
        isRouting = true
        errorText = nil
        sendStatus = nil
        watchRoute = nil

        routeTask = Task {
            do {
                let result = try await routing.route(from: start, to: destination, mode: mode)
                if Task.isCancelled { return }
                route = result
                routeVersion += 1
                isRouting = false

                // Surrounding roads for the watch map; the route still works without them.
                let roads = (try? await roadsService.roads(along: result.coordinates)) ?? []
                if Task.isCancelled { return }
                var packed = WatchPacker.build(route: result, roads: roads)
                packed?.destinationName = destinationName
                watchRoute = packed
            } catch {
                if Task.isCancelled { return }
                isRouting = false
                errorText = error.localizedDescription
            }
        }
    }

    func sendToWatch() {
        guard let watchRoute else { return }
        routeCounter += 1
        let messages = WatchPacker.messages(for: watchRoute, routeId: routeCounter)
        let bytes = messages.reduce(0) { $0 + $1.utf8.count }
        isSending = true
        Task {
            do {
                try await watch.send(messages)
                if watch.isRealDevice {
                    sendStatus = "Đã gửi sang đồng hồ (\(messages.count) gói, \(Self.kb(bytes)))."
                } else {
                    sendStatus = "Đã đóng gói \(messages.count) gói tin (\(Self.kb(bytes))). Gửi thật qua Wear Engine sẽ có khi thêm SDK Huawei."
                }
            } catch {
                sendStatus = "Gửi thất bại: \(error.localizedDescription)"
            }
            isSending = false
        }
    }

    private func startPoint(_ location: CLLocation?, destination: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        if let location {
            let target = CLLocation(latitude: destination.latitude, longitude: destination.longitude)
            if location.distance(from: target) < 150_000 {
                usedDefaultStart = false
                return location.coordinate
            }
        }
        usedDefaultStart = true
        return Self.defaultStart
    }

    static func kb(_ bytes: Int) -> String {
        bytes < 1024 ? "\(bytes) B" : String(format: "%.1f KB", Double(bytes) / 1024)
    }

    static func distanceText(_ meters: Double) -> String {
        if meters < 1000 { return "\(Int((meters / 10).rounded()) * 10) m" }
        return String(format: "%.1f km", meters / 1000).replacingOccurrences(of: ".", with: ",")
    }

    static func durationText(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 60 { return "\(minutes) phút" }
        return "\(minutes / 60) giờ \(minutes % 60) phút"
    }
}
