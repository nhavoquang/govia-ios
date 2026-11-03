import CoreLocation
import Foundation

@MainActor
final class NavModel: ObservableObject {
    /// Used when the phone has no position yet or is far away (for example in the iOS Simulator).
    static let defaultStart = CLLocationCoordinate2D(latitude: 21.0245, longitude: 105.8412)

    @Published var mode: TravelMode = .moto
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
    let watchLink = HuaweiWatchLink()
    private let preview = PreviewWatchLink()
    private var routeTask: Task<Void, Never>?
    private var routeCounter = 0

    init() {
        watchLink.onMessage = { [weak self] text in
            self?.handleWatchMessage(text)
        }
    }

    /// Messages from the watch (see docs/watch-protocol.md):
    /// {"t":"ack","id":N} route received, {"t":"started","id":N} navigation started,
    /// {"t":"reroute","id":N,"at":[lat,lon]} off route, {"t":"arrived","id":N} arrived.
    func handleWatchMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let kind = object["t"] as? String
        else { return }
        switch kind {
        case "ack":
            sendStatus = "Đồng hồ đã nhận đủ lộ trình."
        case "started":
            sendStatus = "Đồng hồ đang chỉ đường."
        case "arrived":
            sendStatus = "Đồng hồ báo đã đến nơi."
        case "reroute":
            guard let at = object["at"] as? [Double], at.count == 2, destination != nil else { return }
            let here = CLLocation(latitude: at[0], longitude: at[1])
            sendStatus = "Đồng hồ báo lệch đường, đang tìm đường mới..."
            recalculate(from: here, thenSend: true)
        default:
            break
        }
    }

    /// Text shared from Google Maps / Apple Maps (Share sheet, or a link pasted in the search box).
    func openShared(_ text: String, from location: CLLocation?) {
        results = []
        errorText = nil
        isSearching = true
        searchText = "Đang mở link bản đồ..."
        Task {
            let resolved = await SharedLink.resolve(text)
            isSearching = false
            switch resolved {
            case .place(let name, let coordinate):
                searchText = name
                setDestination(coordinate, name: name, from: location)
            case .search(let queries, let near):
                searchText = queries.first ?? ""
                isSearching = true
                // Bias to Google's map centre or to where you are; with neither, search everywhere.
                let bias = near ?? location?.coordinate
                let found = await search.searchCascade(queries, near: bias)
                isSearching = false
                if let first = found.first, found.count == 1 || near != nil && Self.within(first, near, meters: 1500) {
                    // One hit, or the nearest hit is where Google's map was centred: use it directly.
                    choose(first, from: location)
                } else if found.isEmpty {
                    errorText = "Không tìm thấy \"\(queries.first ?? "")\". Thử gõ tên ngắn hơn hoặc nhấn giữ trên bản đồ để chọn."
                } else {
                    results = Array(found.prefix(5))
                    errorText = "Chọn đúng địa điểm trong danh sách."
                }
            case nil:
                searchText = ""
                errorText = "Không đọc được địa điểm từ link này."
            }
        }
    }

    private static func within(_ place: Place, _ point: CLLocationCoordinate2D?, meters: Double) -> Bool {
        guard let point else { return false }
        let a = CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)
        return a.distance(from: CLLocation(latitude: point.latitude, longitude: point.longitude)) <= meters
    }

    func runSearch(near: CLLocationCoordinate2D?, autoPick: Bool = false, from location: CLLocation? = nil) {
        let text = searchText
        if SharedLink.looksShared(text) {
            openShared(text, from: location)
            return
        }
        isSearching = true
        errorText = nil
        Task {
            do {
                results = try await search.search(text, near: near ?? Self.defaultStart)
                if results.isEmpty {
                    results = (try? await search.searchNominatim(text, near: near ?? Self.defaultStart)) ?? []
                }
                if results.isEmpty { errorText = "Không tìm thấy địa điểm nào." }
                if autoPick, results.count == 1, let only = results.first {
                    choose(only, from: location)
                }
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

    func recalculate(from location: CLLocation?, thenSend: Bool = false) {
        guard let destination else { return }
        guard let start = startPoint(location, destination: destination) else {
            route = nil
            watchRoute = nil
            routeVersion += 1
            errorText = "Chưa có vị trí của bạn. Hãy bật quyền Vị trí cho GoVia trong Cài đặt rồi thử lại."
            return
        }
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

                // The route alone is enough to navigate: allow sending right away,
                // then add the surrounding roads for the watch map when Overpass answers.
                let name = destinationName
                func pack(_ roads: [RoadLine]) -> WatchRoute? {
                    var packed = WatchPacker.build(route: result, roads: roads)
                    packed?.destinationName = name
                    packed?.mode = mode.rawValue
                    return packed
                }
                watchRoute = pack([])
                let roads = (try? await roadsService.roads(along: result.coordinates)) ?? []
                if Task.isCancelled { return }
                if !roads.isEmpty, let withRoads = pack(roads) {
                    watchRoute = withRoads
                }
                if thenSend && watchRoute != nil {
                    sendToWatch()
                }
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
        let useWatch = watchLink.canUse
        Task {
            do {
                if useWatch {
                    try await watchLink.send(messages)
                    sendStatus = "Đã gửi sang đồng hồ (\(messages.count) gói, \(Self.kb(bytes)))."
                } else {
                    try await preview.send(messages)
                    let reason = watchLink.setupProblem ?? ""
                    sendStatus = "Đã đóng gói \(messages.count) gói tin (\(Self.kb(bytes))), chưa gửi thật. \(reason)"
                }
            } catch {
                sendStatus = "Gửi thất bại: \(error.localizedDescription)"
            }
            isSending = false
        }
    }

    /// The route starts where you are. Only the iOS Simulator (no real GPS) falls back to Hồ Hoàn Kiếm.
    private func startPoint(_ location: CLLocation?, destination: CLLocationCoordinate2D) -> CLLocationCoordinate2D? {
        if let location {
            usedDefaultStart = false
            return location.coordinate
        }
        #if targetEnvironment(simulator)
        usedDefaultStart = true
        return Self.defaultStart
        #else
        usedDefaultStart = false
        return nil
        #endif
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
