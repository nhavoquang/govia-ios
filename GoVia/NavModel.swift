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
    let recents = RecentPlaces()
    /// Watch app settings, edited on the phone and sent with every route.
    let watchSettings = WatchSettings()
    /// Turn-by-turn as iPhone notifications (mirrored to any Huawei watch by Huawei Health).
    let guidance = PhoneGuidance()
    private let preview = PreviewWatchLink()
    private var routeTask: Task<Void, Never>?
    private var routeCounter = 0

    init() {
        watchLink.onMessage = { [weak self] text in
            self?.handleWatchMessage(text)
        }
        guidance.onReroute = { [weak self] location in
            self?.recalculate(from: location)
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
            let id = (object["id"] as? Int) ?? awaitingAck
            if let id, let waiting = awaitingAck, id != waiting { return }  // ack for an older route
            lastAckedId = id
            if !isSending { sendStatus = L("Đồng hồ đã nhận đủ lộ trình.", "The watch received the whole route.") }
        case "started":
            sendStatus = L("Đồng hồ đang chỉ đường.", "The watch is navigating.")
        case "arrived":
            sendStatus = L("Đồng hồ báo đã đến nơi.", "The watch says you have arrived.")
        case "reroute":
            guard let at = object["at"] as? [Double], at.count == 2, destination != nil else { return }
            let here = CLLocation(latitude: at[0], longitude: at[1])
            sendStatus = L("Đồng hồ báo lệch đường, đang tìm đường mới...", "The watch is off route, finding a new route...")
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
        searchText = L("Đang mở link bản đồ...", "Opening the map link...")
        Task {
            let resolved = await SharedLink.resolve(text)
            isSearching = false
            switch resolved {
            case .place(let name, let coordinate):
                searchText = name
                recents.add(Place(name: name, detail: "", coordinate: coordinate))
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
                    errorText = L("Không tìm thấy \"\(queries.first ?? "")\". Thử gõ tên ngắn hơn hoặc nhấn giữ trên bản đồ để chọn.", "Could not find \"\(queries.first ?? "")\". Try a shorter name or long-press the map.")
                } else {
                    results = Array(found.prefix(5))
                    errorText = L("Chọn đúng địa điểm trong danh sách.", "Pick the right place from the list.")
                }
            case nil:
                searchText = ""
                errorText = L("Không đọc được địa điểm từ link này.", "Could not read a place from this link.")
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
                if results.isEmpty { errorText = L("Không tìm thấy địa điểm nào.", "No places found.") }
                if autoPick, results.count == 1, let only = results.first {
                    choose(only, from: location)
                }
            } catch {
                errorText = L("Không tìm được: \(error.localizedDescription)", "Search failed: \(error.localizedDescription)")
            }
            isSearching = false
        }
    }

    func choose(_ place: Place, from location: CLLocation?) {
        results = []
        recents.add(place)
        searchText = place.name
        setDestination(place.coordinate, name: place.name, from: location)
    }

    func setDestination(_ coordinate: CLLocationCoordinate2D, name: String = L("Điểm đã chọn", "Selected place"), from location: CLLocation?) {
        destination = coordinate
        destinationName = name
        recalculate(from: location)
    }

    func startPhoneGuidance() {
        guard let route else { return }
        guidance.start(route: route, destinationName: destinationName)
    }

    func clear() {
        guidance.stop()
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
            errorText = L("Chưa có vị trí của bạn. Hãy bật quyền Vị trí cho GoVia trong Cài đặt rồi thử lại.", "Your location is not available. Allow Location for GoVia in Settings and try again.")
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
                guidance.replace(route: result)

                // The route alone is enough to navigate: allow sending right away,
                // then add the surrounding roads for the watch map when Overpass answers.
                let name = destinationName
                func pack(_ features: MapFeatures) -> WatchRoute? {
                    var packed = WatchPacker.build(route: result, features: features)
                    packed?.destinationName = name
                    packed?.mode = mode.rawValue
                    return packed
                }
                watchRoute = pack(MapFeatures())
                let features = (try? await roadsService.features(along: result.coordinates)) ?? MapFeatures()
                if Task.isCancelled { return }
                if !features.roads.isEmpty || !features.water.isEmpty, let full = pack(features) {
                    watchRoute = full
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
        let routeId = routeCounter
        // Settings go first so the watch applies the theme and zoom before drawing the route.
        let messages = [watchSettings.message] + WatchPacker.messages(for: watchRoute, routeId: routeId)
        let bytes = messages.reduce(0) { $0 + $1.utf8.count }
        isSending = true
        let useWatch = watchLink.canUse
        // The watch acks right after "end", often while map detail is still being sent.
        awaitingAck = routeId
        Task {
            do {
                if useWatch {
                    let report = try await watchLink.send(messages)
                    if report.sent > 0 { watchSettings.markSynced() }
                    let missing = report.extrasFailed == 0 ? "" : L(" (thiếu \(report.extrasFailed) gói chi tiết bản đồ)", " (\(report.extrasFailed) map detail packets missing)")
                    if lastAckedId == routeId {
                        sendStatus = L("Đồng hồ đã nhận đủ lộ trình", "The watch received the whole route") + missing + "."
                    } else {
                        // Only the watch's "ack" proves it took the route; until then say "waiting".
                        sendStatus = L("Đã gửi \(messages.count) gói (\(Self.kb(bytes)))", "Sent \(messages.count) packets (\(Self.kb(bytes)))") + missing + L(", đang chờ đồng hồ xác nhận...", ", waiting for the watch to confirm...")
                        waitForAck(routeId)
                    }
                } else {
                    try await preview.send(messages)
                    let reason = watchLink.setupProblem ?? ""
                    sendStatus = L("Đã đóng gói \(messages.count) gói tin (\(Self.kb(bytes))), chưa gửi thật. \(reason)", "Packed \(messages.count) packets (\(Self.kb(bytes))), not sent yet. \(reason)")
                }
            } catch {
                awaitingAck = nil
                sendStatus = L("Gửi thất bại: \(error.localizedDescription)", "Sending failed: \(error.localizedDescription)")
            }
            isSending = false
        }
    }

    /// Route id we sent last, and the last one the watch acknowledged.
    private var awaitingAck: Int?
    private var lastAckedId: Int?

    private func waitForAck(_ routeId: Int) {
        Task {
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard awaitingAck == routeId, lastAckedId != routeId else { return }
            sendStatus = L("Đã gửi nhưng đồng hồ chưa xác nhận. Xem GoVia trên đồng hồ đã hiện đường chưa; nếu chưa, mở màn hình chính GoVia rồi gửi lại.", "Sent, but the watch has not confirmed. Check whether GoVia on the watch shows the route; if not, open the GoVia home screen and send again.")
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
        if minutes < 60 { return L("\(minutes) phút", "\(minutes) min") }
        return L("\(minutes / 60) giờ \(minutes % 60) phút", "\(minutes / 60) h \(minutes % 60) min")
    }
}
