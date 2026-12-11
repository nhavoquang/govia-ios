import CoreLocation
import Foundation

struct MapSpeedSign: Equatable {
    var limit: Int
    var location: CLLocationCoordinate2D

    static func == (a: MapSpeedSign, b: MapSpeedSign) -> Bool {
        a.limit == b.limit &&
            a.location.latitude == b.location.latitude &&
            a.location.longitude == b.location.longitude
    }
}

struct UpcomingRoadAlert: Equatable {
    enum Kind: String {
        case speedCamera
        case trafficLight
        case school
        case hospital
        case market
        case residential
    }
    var kind: Kind
    var title: String
    var distanceMeters: Int
}

@MainActor
final class NavModel: ObservableObject {
    /// Used when the phone has no position yet or is far away (for example in the iOS Simulator).
    static let defaultStart = CLLocationCoordinate2D(latitude: 21.0245, longitude: 105.8412)

    @Published var mode: TravelMode = .moto
    @Published var destination: CLLocationCoordinate2D?
    @Published var destinationName = ""
    @Published var route: RouteResult?
    @Published var routeVersion = 0
    /// Routes the rider can choose from (fastest first); `route` is `alternatives[selectedRoute]`.
    @Published var alternatives: [RouteResult] = []
    @Published var selectedRoute = 0
    /// Changes when a new set of routes arrives (not when another one of them is picked).
    @Published var alternativesVersion = 0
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
    /// In-place route simulator for desk testing.
    let simulator = RouteSimulator()
    /// Turn-by-turn as iPhone notifications (mirrored to any Huawei watch by Huawei Health).
    let guidance = PhoneGuidance()
    private let preview = PreviewWatchLink()
    private var routeTask: Task<Void, Never>?
    /// Looks for more route choices from Apple Maps after the first routes are shown.
    private var appleTask: Task<Void, Never>?
    /// Route ids keep counting across app launches, so the watch never sees an id twice.
    private var routeCounter = UserDefaults.standard.integer(forKey: "routeCounter") {
        didSet { UserDefaults.standard.set(routeCounter, forKey: "routeCounter") }
    }
    /// Keeps the app alive in the background while the watch navigates, so reroutes get answered.
    private let keepAlive = WatchKeepAlive()
    /// True between the watch's "started" and its "arrived" / "ended".
    @Published private(set) var watchNavigating = false {
        didSet { guidance.suppressNotifications = watchNavigating }
    }
    /// Traffic lights, speed cameras and notable POIs along the current route for the iPhone map & HUD.
    @Published private(set) var mapSignals: [MapSignal] = []
    @Published private(set) var mapSpeedSigns: [MapSpeedSign] = []
    @Published private(set) var mapPlaces: [MapPlace] = []
    @Published private(set) var mapAlertsVersion = 0
    /// True once the user taps Start / Send to watch / Phone guidance on iPhone (even without a watch connected).
    @Published var phoneNavStarted = false
    /// Live iPhone navigation HUD metrics (synced with real GPS, RouteSimulator, and Watch stream).
    @Published private(set) var currentSpeedKmh = 0
    @Published private(set) var currentSpeedLimit = 0
    @Published private(set) var activeTurn: RouteTurn?
    @Published private(set) var nextTurn: RouteTurn?
    @Published private(set) var distanceToTurn: Double = 0
    @Published private(set) var remainingDistance: Double = 0
    @Published private(set) var remainingDuration: Double = 0
    @Published private(set) var upcomingAlert: UpcomingRoadAlert?
    private var signalsTask: Task<Void, Never>?

    var isPhoneNavActive: Bool {
        phoneNavStarted || watchNavigating || guidance.isActive || simulator.isActive
    }
    private var rerouteGate = RerouteGate()
    /// Map detail of the last route; a reroute reuses it if Overpass is slow, so the new route is not delayed.
    private var lastFeatures = MapFeatures()
    /// A send that was asked for while another one was running; sent as soon as that one ends.
    private var pendingSend = false
    /// True while the roads around the route are still being fetched: a send now would leave the watch map empty.
    private var mapPending = false
    private var sendWhenMapReady = false
    /// Live phone -> watch GPS (`pos`) and sliding viewport (`vp`) state for the active watch trip.
    private var activeWatchRouteId: Int?
    private var lastLivePosSentAt: Date = .distantPast
    private var lastViewportCenter: CLLocation?
    private var imgFrameSeq: Int = 0
    private var lastImgSentAt: Date = .distantPast
    private var lastImgCoord: CLLocationCoordinate2D?
    /// 2D HD tiles: what each of the watch's tile slots holds, the 2x2 block it needs, the slot being sent, and the grid origin.
    private var tileSlots: [WatchMapSnapshotter.TileKey?] = Array(repeating: nil, count: WatchTileGrid.slotCount)
    private var tileBlock: WatchMapSnapshotter.TileKey?
    private var tilePending: Int?
    private var tileAnchor: CLLocationCoordinate2D?
    private var lastImgHeading: Double = -999
    private var lastImgOffState: Int = -1
    private var imgRenderTask: Task<Void, Never>?
    /// "Ảnh lớn" mode: what was sent for this route, the last picture sent while off the route, and the send in progress.
    private var picPlan: WatchPicturePlan?
    private var picOff: (at: CLLocation, heading: Double)?
    private var picTask: Task<Void, Never>?
    /// Goes up whenever older pictures stop being valid (new route, changed settings).
    private var picSession = 0
    /// The watch shows no picture yet: send a quick coarse one ahead of the full one.
    private var picFirst = true
    /// The coarse first picture went along with the route, so the watch's map page opens with it.
    private var picWithRoute = false
    private var picNumber = UserDefaults.standard.integer(forKey: "watch.picNumber")
    /// Measured time to draw and send one picture.
    private var picTransferS = 3.5
    /// The watch's answer to the picture on its way: shown or not, and the messages it wants again.
    private var picAnswer: (id: Int, ok: Bool)?
    private var picWanted: (id: Int, messages: [Int])?
    /// Riding fast with the map zoomed in: pictures show more road, or they could not keep up.
    private var picWide = false
    /// The watch's map page said it can take pictures. Anything sent before that is lost: the page is still opening.
    private var picReady = false
    /// That message can get lost, and watch versions before 1.0.62 never send it: start anyway at this time.
    private var picFallbackAt = Date.distantFuture
    /// When the picture on its way started to go out (nil = still being drawn).
    private var picSendAt: Date?
    private var picRetryAt = Date.distantPast
    private var imgRouteIdx = 0
    private var imgRouteCount = 0

    /// The part of the route still ahead of the rider, starting at the rider: the watch map shows no route behind them.
    private func routeAhead(_ all: [CLLocationCoordinate2D], from c: CLLocationCoordinate2D) -> [CLLocationCoordinate2D] {
        guard all.count > 1 else { return all }
        if all.count != imgRouteCount { imgRouteCount = all.count; imgRouteIdx = 0 }
        let cosLat = cos(c.latitude * .pi / 180)
        let lo = max(0, imgRouteIdx - 3), hi = min(all.count - 1, imgRouteIdx + 400)
        var best = lo
        var bestD = Double.greatestFiniteMagnitude
        for i in lo...hi {
            let dy = all[i].latitude - c.latitude
            let dx = (all[i].longitude - c.longitude) * cosLat
            let d = dx * dx + dy * dy
            if d < bestD { bestD = d; best = i }
        }
        imgRouteIdx = best
        // Keep the nearest vertex only if the rider has not passed it yet.
        var first = best
        if best < all.count - 1 {
            let sx = (all[best + 1].longitude - all[best].longitude) * cosLat
            let sy = all[best + 1].latitude - all[best].latitude
            let rx = (all[best].longitude - c.longitude) * cosLat
            let ry = all[best].latitude - c.latitude
            if rx * sx + ry * sy < 0 { first = best + 1 }
        }
        return [c] + Array(all[first...])
    }
    @Published private(set) var lastLiveLocation: CLLocation?
    private var liveBeaconTask: Task<Void, Never>?
    private var posSeq: Int = 0
    private var lockedHeading: Int?
    private var offConsecutive: Int = 0
    private var offState: Int = 0
    private var offSince: Date?
    private var deviationOrigin: CLLocationCoordinate2D?
    private var currentAnchor: (Int, Int)?
    private var currentGreyZ: String?
    private var sentGreyZ: String?
    private var rerouteCase: WatchPacker.RerouteCase?
    private var caseBStartedAt: Date?
    private var onNewRouteConsecutive: Int = 0
    private var lastAutoRerouteAt: Date = .distantPast
    private var previousRouteCoords: [CLLocationCoordinate2D] = []
    private var pendingRerouteClassification = false
    private var lastSentTurnStreet = ""

    init() {
        watchLink.onMessage = { [weak self] text in
            self?.handleWatchMessage(text)
        }
        keepAlive.onLocation = { [weak self] location in
            guard let self, !self.simulator.isActive else { return }
            self.streamWatchLocation(location)
        }
        simulator.onLocation = { [weak self] location in
            self?.streamWatchLocation(location, force: true)
        }
        guidance.onReroute = { [weak self] location in
            guard let self else { return }
            guard self.rerouteGate.shouldStart(routeId: nil, currentId: self.routeCounter,
                                               busy: self.isRouting || self.isSending, now: Date()) else { return }
            let heading = location.course >= 0 && location.speed > 1 ? location.course : nil
            // While the watch navigates, it gets the new route too, so phone and watch agree.
            self.recalculate(from: location, thenSend: self.watchNavigating, heading: heading, isReroute: true)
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
            if let id { activeWatchRouteId = id }
            if !isSending { sendStatus = L("Đồng hồ đã nhận đủ lộ trình.", "The watch received the whole route.") }
        case "started":
            if let id = object["id"] as? Int {
                activeWatchRouteId = id
                lastAckedId = id
            } else if let waiting = awaitingAck {
                lastAckedId = waiting
            }
            sendStatus = L("Đồng hồ đang chỉ đường.", "The watch is navigating.")
            watchNavigating = true
            lastViewportCenter = nil
            keepAlive.start(expectedSeconds: route?.duration ?? 3600)
            startLiveBeacon()
            ActiveTrip.save(destination: destination, name: destinationName, mode: mode)
            if let loc = lastLiveLocation ?? keepAlive.lastLocation {
                streamWatchLocation(loc, force: true)
            }
        case "rdy":
            // The watch's map page has just opened and holds no picture. It repeats this until one arrives.
            picReady = true
            // It has the picture that came along with the route; the full one follows on its own.
            if let held = object["p"] as? Int, held > 0 { return }
            if picTask != nil {
                // Still being drawn, or just sent: that one will do.
                guard let sentAt = picSendAt, Date().timeIntervalSince(sentAt) > 2.5 else { return }
            }
            lastImgCoord = nil
            watchLink.clearPendingImageChunks()
            if let loc = lastLiveLocation ?? keepAlive.lastLocation { streamWatchLocation(loc, force: true) }
        case "pok":
            if let id = object["id"] as? Int { picAnswer = (id: id, ok: (object["e"] as? Int ?? 0) == 0) }
        case "pre":
            if let id = object["id"] as? Int, let list = object["m"] as? [Int] { picWanted = (id: id, messages: list) }
        case "arrived":
            sendStatus = L("Đồng hồ báo đã đến nơi.", "The watch says you have arrived.")
            endWatchTrip()
        case "ended":
            sendStatus = L("Đã dừng chỉ đường trên đồng hồ.", "Navigation stopped on the watch.")
            endWatchTrip()
        case "reroute":
            guard let at = object["at"] as? [Double], at.count == 2,
                  at[0].isFinite, at[1].isFinite, abs(at[0]) <= 90, abs(at[1]) <= 180 else { return }
            // iOS may have closed the app during the trip: pick the destination up again.
            if destination == nil, let trip = ActiveTrip.load() {
                destination = trip.destination
                destinationName = trip.name
                mode = trip.mode
            }
            guard destination != nil else { return }
            let id = object["id"] as? Int
            guard rerouteGate.shouldStart(routeId: id, currentId: routeCounter,
                                          busy: isRouting || isSending, now: Date()) else { return }
            if !watchNavigating {
                watchNavigating = true
                keepAlive.start(expectedSeconds: route?.duration ?? 3600)
            }
            let heading = (object["h"] as? Double).flatMap { $0.isFinite ? $0 : nil }
            let here = CLLocation(latitude: at[0], longitude: at[1])
            previousRouteCoords = route?.coordinates ?? []
            deviationOrigin = here.coordinate
            pendingRerouteClassification = true
            sendStatus = L("Đồng hồ báo lệch đường, đang tìm đường mới...", "The watch is off route, finding a new route...")
            recalculate(from: here, thenSend: true, heading: heading, isReroute: true)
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

    private func endWatchTrip() {
        simulator.stop()
        watchNavigating = false
        activeWatchRouteId = nil
        lastViewportCenter = nil
        imgRenderTask?.cancel()
        imgRenderTask = nil
        lastImgCoord = nil
        lastImgSentAt = .distantPast
        lastImgOffState = -1
        watchLink.clearPendingImageChunks()
        liveBeaconTask?.cancel()
        liveBeaconTask = nil
        resetOffRouteState()
        keepAlive.stop()
        ActiveTrip.clear()
    }

    private func resetOffRouteState() {
        offConsecutive = 0
        offState = 0
        offSince = nil
        deviationOrigin = nil
        currentAnchor = nil
        currentGreyZ = nil
        sentGreyZ = nil
        rerouteCase = nil
        caseBStartedAt = nil
        onNewRouteConsecutive = 0
        pendingRerouteClassification = false
        lastSentTurnStreet = ""
    }

    /// Periodic 0.55 s heartbeat: riding (`v >= 10 km/h`) streams `pos` every ~0.6 s;
    /// slow/stopped (`v < 10 km/h`) relaxes to ~1.15 s while keeping the watch GPS badge clear.
    private func startLiveBeacon() {
        liveBeaconTask?.cancel()
        liveBeaconTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 550_000_000)
                guard let self, self.activeWatchRouteId != nil else { return }
                if let loc = self.lastLiveLocation ?? self.keepAlive.lastLocation {
                    self.streamWatchLocation(loc)
                }
            }
        }
    }

    /// Feeds live iPhone GPS fixes to the watch:
    /// - `pos` (<= 120 B): 0.60 s when riding (>= 10 km/h), 1.15 s when slow/stopped; heading locked < 7 km/h.
    /// - Fast off-route (1-2 s), auto-reroute (>= 4 s or > 55 m, 8 s cooldown), and Case A / Case B recovery.
    /// - `vp` (<= 850 B): sent independently every ~160 m moved, queued behind `pos` in `HuaweiWatchLink`.
    func streamWatchLocation(_ location: CLLocation, force: Bool = false) {
        guard location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 100 else { return }
        lastLiveLocation = location
        guard let routeId = activeWatchRouteId, watchLink.canUse, !isSending else { return }

        let now = Date()
        let speedKmh = location.speed > 0 ? location.speed * 3.6 : 0
        updatePhoneHud(at: location)
        let minInterval: TimeInterval = speedKmh >= 10 ? 0.58 : 1.12
        guard force || now.timeIntervalSince(lastLivePosSentAt) >= minInterval else { return }

        // Lock heading below 7 km/h so the watch map does not spin at traffic lights.
        if speedKmh >= 7 && location.course >= 0 {
            lockedHeading = Int(location.course.rounded()) % 360
        }

        // Evaluate off-route / reroute / Case A / Case B + speed limits + traveledM + exact turn distance `td` + snappedCoord.
        var triggerRerouteNow = false
        var sl = 0, nsl = 0
        var snappedTraveledM: Int?
        var nextTurnDistM: Int?
        var snappedCoord: CLLocationCoordinate2D?
        var snappedHeadingDeg: Double?
        var upcomingStreet = ""
        if let wRoute = watchRoute, wRoute.route.count >= 2,
           let snap = WatchPacker.snapPoint(WatchPacker.project(location.coordinate, origin: wRoute.origin), to: wRoute.route) {
            snappedHeadingDeg = snap.headingDeg
            // Unproject snapped point back to lat/lon so `vp` extraction stays centered on the road despite GPS jitter.
            let latRad = wRoute.origin.latitude * .pi / 180
            snappedCoord = CLLocationCoordinate2D(
                latitude: wRoute.origin.latitude + snap.y / 110_540.0,
                longitude: wRoute.origin.longitude + snap.x / max(10_000.0, cos(latRad) * 111_320.0)
            )
            // Compute cumulative polyline distances once to get exact `snappedS` and `nextTurnS - snappedS` (`td`).
            var cum = [Double](repeating: 0, count: wRoute.route.count)
            for i in 1..<wRoute.route.count {
                cum[i] = cum[i - 1] + hypot(Double(wRoute.route[i][0] - wRoute.route[i - 1][0]),
                                            Double(wRoute.route[i][1] - wRoute.route[i - 1][1]))
            }
            let traveledM = cum[min(snap.seg, cum.count - 1)] +
                hypot(snap.x - Double(wRoute.route[min(snap.seg, wRoute.route.count - 1)][0]),
                      snap.y - Double(wRoute.route[min(snap.seg, wRoute.route.count - 1)][1]))
            snappedTraveledM = Int(traveledM.rounded())
            if let nextTurn = wRoute.turns.first(where: { cum[min(max(0, $0.at), cum.count - 1)] > traveledM + 2.0 }) ?? wRoute.turns.last {
                let turnS = cum[min(max(0, nextTurn.at), cum.count - 1)]
                nextTurnDistM = max(0, Int((turnS - traveledM).rounded()))
                if !nextTurn.street.isEmpty { upcomingStreet = nextTurn.street }
            }
            if !wRoute.speeds.isEmpty {
                let info = WatchPacker.speedLimitInfo(at: traveledM, speeds: wRoute.speeds)
                sl = info.sl
                nsl = info.nsl
            }
            let acc = location.horizontalAccuracy

            if let rCase = rerouteCase {
                switch rCase {
                case .rejoinOldRoute:
                    if acc <= 30 && snap.dist <= 15 {
                        let aligned: Bool
                        if speedKmh >= 7, location.course >= 0 {
                            aligned = Self.angleDiffDeg(location.course, snap.headingDeg) <= 35
                        } else {
                            aligned = true
                        }
                        if aligned {
                            onNewRouteConsecutive += 1
                            if onNewRouteConsecutive >= 2 {
                                offState = 0
                                currentAnchor = nil
                                currentGreyZ = ""
                                rerouteCase = nil
                                onNewRouteConsecutive = 0
                            }
                        } else {
                            onNewRouteConsecutive = 0
                        }
                    } else {
                        onNewRouteConsecutive = 0
                    }
                case .branchNewDirection:
                    let elapsed = caseBStartedAt.map { now.timeIntervalSince($0) } ?? 99
                    let movedFromDev: Double
                    if let dev = deviationOrigin {
                        movedFromDev = location.distance(from: CLLocation(latitude: dev.latitude, longitude: dev.longitude))
                    } else {
                        movedFromDev = 999
                    }
                    if elapsed >= 3.8 || movedFromDev >= 120 {
                        offState = 0
                        currentAnchor = nil
                        currentGreyZ = nil
                        rerouteCase = nil
                        caseBStartedAt = nil
                    }
                }
            } else if acc <= 35 {
                if acc <= 25 && snap.dist > 22 {
                    offConsecutive += 1
                    if offConsecutive >= 2 {
                        if offState == 0 {
                            offState = 1
                            offSince = now
                            deviationOrigin = location.coordinate
                        }
                        currentAnchor = (Int(snap.x.rounded()), Int(snap.y.rounded()))
                    }
                    let offElapsed = offSince.map { now.timeIntervalSince($0) } ?? 0
                    if (snap.dist > 55 || offElapsed >= 4.0),
                       offState != 2,
                       !isRouting,
                       now.timeIntervalSince(lastAutoRerouteAt) >= 8.0,
                       destination != nil {
                        offState = 2
                        lastAutoRerouteAt = now
                        triggerRerouteNow = true
                    }
                } else if snap.dist <= 15 {
                    offConsecutive = 0
                    if offState == 1 {
                        let aligned = speedKmh < 7 || location.course < 0 || Self.angleDiffDeg(location.course, snap.headingDeg) <= 40
                        if aligned {
                            onNewRouteConsecutive += 1
                            if onNewRouteConsecutive >= 2 {
                                offState = 0
                                offSince = nil
                                currentAnchor = nil
                                onNewRouteConsecutive = 0
                            }
                        }
                    }
                } else {
                    offConsecutive = 0
                }
            }
        }

        lastLivePosSentAt = now
        posSeq += 1
        var turnNameToSend: String?
        if !upcomingStreet.isEmpty && upcomingStreet != lastSentTurnStreet {
            lastSentTurnStreet = upcomingStreet
            turnNameToSend = upcomingStreet
        }
        var alertKind = 0
        var alertDist = 0
        if watchSettings.showAlerts, !mapSignals.isEmpty {
            let refCoord = (offState == 0 ? snappedCoord : nil) ?? location.coordinate
            let hdgDeg = (location.course >= 0 && location.speed > 0.8) ? location.course : Double(lockedHeading ?? -1)
            let hRad = hdgDeg >= 0 ? hdgDeg * .pi / 180.0 : nil
            let cosLat = cos(refCoord.latitude * .pi / 180.0)
            var bestScore = Double.greatestFiniteMagnitude
            for sig in mapSignals {
                let dy = (sig.location.latitude - refCoord.latitude) * 111_320.0
                let dx = (sig.location.longitude - refCoord.longitude) * 111_320.0 * cosLat
                let dist = hypot(dx, dy)
                guard dist >= 10 && dist <= 350 else { continue }
                if let hRad {
                    let forward = dx * sin(hRad) + dy * cos(hRad)
                    if forward < 0 { continue } // Already behind the rider
                }
                let kindCode = sig.kind == .speedCamera ? 2 : 1
                // Prefer speed cameras over traffic lights when both are within range
                let score = dist - (kindCode == 2 ? 120.0 : 0.0)
                if score < bestScore {
                    bestScore = score
                    alertKind = kindCode
                    alertDist = Int(dist.rounded())
                }
            }
        }
        let posPacket = WatchPacker.positionMessage(
            location: location,
            routeId: routeId,
            seq: posSeq,
            lockedHeading: lockedHeading,
            off: offState,
            anchor: offState == 1 ? currentAnchor : nil,
            sl: watchSettings.showSpeedLimit ? sl : 0,
            nsl: watchSettings.showSpeedLimit ? nsl : 0,
            mode: watchSettings.mapMode,
            traveledM: offState == 0 ? snappedTraveledM : nil,
            turnDistM: offState == 0 ? nextTurnDistM : nil,
            turnName: turnNameToSend,
            alertKind: alertKind,
            alertDist: alertDist
        )

        var packets: [String] = [posPacket]

        // Send `vp` independently (~150 m moved) centered on `snappedCoord` (never raw jittery GPS),
        // or when `grey` overlay changes. Skipped in HD Map Image mode (iPhone streams JPEG frames instead).
        let greyChanged = currentGreyZ != sentGreyZ
        if !watchSettings.hdImageMode, !watchSettings.bigPictureMode, let origin = watchRoute?.origin {
            let needVp = !lastFeatures.roads.isEmpty &&
                (force || lastViewportCenter == nil || location.distance(from: lastViewportCenter!) >= 150)
            if needVp {
                let heading = location.course >= 0 && location.speed > 0.8 ? location.course : nil
                let vpCenter = (offState == 0 ? snappedCoord : nil) ?? location.coordinate
                let isGT = watchSettings.roadDetail == .full
                if let vp = WatchPacker.viewportMessage(features: lastFeatures, origin: origin,
                                                        center: vpCenter, heading: heading,
                                                        routeId: routeId, radius: 340,
                                                        greyZ: greyChanged ? currentGreyZ : nil,
                                                        nextTurnStreet: upcomingStreet.isEmpty ? nil : upcomingStreet,
                                                        roadDetail: watchSettings.roadDetail.rawValue,
                                                        includeLabels: watchSettings.showStreetNames,
                                                        showBlocks: isGT && watchSettings.showBlocks,
                                                        showAlerts: isGT && watchSettings.showAlerts) {
                    packets.append(vp)
                    lastViewportCenter = location
                    if greyChanged { sentGreyZ = currentGreyZ }
                }
            } else if greyChanged, let gz = currentGreyZ {
                packets.append(WatchPacker.greyOverlayMessage(greyZ: gz, routeId: routeId))
                sentGreyZ = gz
            }
        }

        Task {
            _ = await watchLink.sendLive(packets)
        }

        // 2D HD Map Image mode: the watch holds a 2x2 block of north-up map tiles on a fixed world grid and slides and
        // rotates them with the live position. Here we send, one at a time, the missing tile nearest ahead of the rider,
        // and nothing at all once the watch has the whole block.
        // Drop a queued tile the rider has already left far behind (never keep sending old pictures).
        if watchSettings.hdImageMode, watchLink.hasPendingImageChunks, let p = tilePending, let k = tileSlots[p], let an = tileAnchor {
            let tmm = WatchMapSnapshotter.testMode(watchSettings.hdTestMode)
            let tm2 = WatchMapSnapshotter.tileMeters(zoom: watchSettings.zoom, round: watchSettings.faceShape == .round, scale: tmm.scale)
            let me2 = WatchMapSnapshotter.tileKey(location.coordinate, anchor: an, tileM: tm2)
            if max(abs(k.i - me2.i), abs(k.j - me2.j)) > 1 {
                watchLink.clearPendingImageChunks()
                tileSlots[p] = nil
                tilePending = nil
            }
        }
        if watchSettings.hdImageMode, imgRenderTask == nil, !watchLink.hasPendingImageChunks {
            if lastImgCoord == nil {
                tileSlots = Array(repeating: nil, count: WatchTileGrid.slotCount)
                tileBlock = nil
                tilePending = nil
                lastImgCoord = location.coordinate
            }
            if let p = tilePending, watchLink.imgFrameFailed { tileSlots[p] = nil }
            tilePending = nil
            let center = (offState == 0 ? snappedCoord : nil) ?? location.coordinate
            let baseHeading: Double
            if speedKmh >= 7 && location.course >= 0 {
                baseHeading = location.course
            } else if let lh = lockedHeading {
                baseHeading = Double(lh)
            } else if let sh = snappedHeadingDeg {
                baseHeading = sh
            } else if let coords = route?.coordinates, coords.count >= 2 {
                baseHeading = Self.bearingDeg(from: coords[0], to: coords[1])
            } else {
                baseHeading = 0
            }
            let tm = WatchMapSnapshotter.testMode(watchSettings.hdTestMode)
            let zoom = watchSettings.zoom
            let isRound = watchSettings.faceShape == .round
            let tileM = WatchMapSnapshotter.tileMeters(zoom: zoom, round: isRound, scale: tm.scale)
            if tileAnchor == nil { tileAnchor = center }
            let anchor = tileAnchor ?? center
            // Middle of the visible map: ahead along the ROUTE (so tiles load along the way to go), else along the heading.
            let rider = WatchMapSnapshotter.local(center, anchor)
            let aheadM = WatchMapSnapshotter.focusAheadMeters(zoom: zoom, round: isRound)
            let hRad = baseHeading * .pi / 180
            var focus = (x: rider.x + sin(hRad) * aheadM, y: rider.y + cos(hRad) * aheadM)
            if offState == 0 {
                var left = aheadM, prev = rider
                for c in routeAhead(route?.coordinates ?? [], from: center) {
                    let p = WatchMapSnapshotter.local(c, anchor)
                    let d = hypot(p.x - prev.x, p.y - prev.y)
                    if d >= left, d > 0 {
                        focus = (x: prev.x + (p.x - prev.x) * left / d, y: prev.y + (p.y - prev.y) * left / d)
                        break
                    }
                    left -= d
                    prev = p
                }
            }
            let block = WatchTileGrid.block(focusX: focus.x, focusY: focus.y, tileM: tileM, previous: tileBlock)
            tileBlock = block
            if let (key, slot) = WatchTileGrid.next(slots: tileSlots, block: block,
                                                    rider: WatchMapSnapshotter.tileKey(center, anchor: anchor, tileM: tileM),
                                                    focusX: focus.x, focusY: focus.y, tileM: tileM) {
                tileSlots[slot] = key
                tilePending = slot
                imgFrameSeq += 1
                let frameId = imgFrameSeq
                let tc = WatchMapSnapshotter.tileCenter(key, anchor: anchor, tileM: tileM)
                // The route is NOT drawn into the picture: the watch draws it itself.
                let coords: [CLLocationCoordinate2D] = []
                let style = watchSettings.hdMapStyle
                let showPOI = watchSettings.hdShowPOI
                let showBuildings = watchSettings.hdShowBuildings
                let testMode = watchSettings.hdTestMode
                lastImgSentAt = now
                imgRenderTask = Task { [weak self] in
                    defer { self?.imgRenderTask = nil }
                    let renderStart = Date()
                    guard let frame = await WatchMapSnapshotter.renderFrame(
                        id: frameId,
                        center: tc,
                        headingDeg: 0,
                        zoom: zoom,
                        style: style,
                        showPOI: showPOI,
                        showBuildings: showBuildings,
                        routeCoords: coords,
                        round: isRound,
                        mode: testMode,
                        tileSlot: slot
                    ) else {
                        if let self, !Task.isCancelled {
                            let why = WatchMapSnapshotter.lastFailure.replacingOccurrences(of: "\"", with: "")
                            self.tileSlots[slot] = nil
                            self.watchLink.diag("tile T\(frameId) FAILED (\(why)) after \(Int(Date().timeIntervalSince(renderStart) * 1000))ms")
                            await self.watchLink.sendImageFrame(["{\"t\":\"dbg\",\"m\":\"RND \(why)\"}"])
                        }
                        return
                    }
                    guard !Task.isCancelled else { self?.tileSlots[slot] = nil; return }
                    guard let self, self.activeWatchRouteId != nil, self.watchSettings.hdImageMode else { return }
                    self.watchLink.diag("tile T\(frameId) slot \(slot) (\(key.i),\(key.j)) \(frame.chunks.count) chunks max \(frame.chunks.map { $0.utf8.count }.max() ?? 0) B, total \(frame.byteCount) B render \(Int(Date().timeIntervalSince(renderStart) * 1000))ms")
                    self.watchLink.imgPacingNs = UInt64(tm.pacingMs) * 1_000_000
                    self.watchLink.imgWindow = tm.window
                    self.watchLink.imgModeTag = "T\(testMode) s\(slot)"
                    await self.watchLink.sendImageFrame(frame.chunks)
                }
            }
        }

        if watchSettings.bigPictureMode {
            let onRoute = offState == 0 && snappedTraveledM != nil
            let heading = speedKmh >= 7 && location.course >= 0 ? location.course : (lockedHeading.map(Double.init) ?? snappedHeadingDeg ?? 0)
            sendPictureIfNeeded(location: location, traveled: onRoute ? snappedTraveledM.map(Double.init) : nil,
                                speed: max(0, location.speed), heading: heading)
        }

        if triggerRerouteNow {
            previousRouteCoords = route?.coordinates ?? []
            pendingRerouteClassification = true
            let heading = (speedKmh >= 10 && location.course >= 0) ? location.course : nil
            sendStatus = L("Đang tìm đường mới...", "Finding a new route...")
            recalculate(from: location, thenSend: true, heading: heading, isReroute: true)
        }
    }

    /// "Ảnh lớn" mode: sends the next big picture when the watch needs one. The watch holds the picture in use and the
    /// one after it, so after a turn it can switch at once instead of waiting for a transfer.
    private func sendPictureIfNeeded(location: CLLocation, traveled: Double?, speed: Double, heading: Double) {
        // `lastImgCoord` is cleared on a new route and on changed settings.
        if lastImgCoord == nil {
            lastImgCoord = location.coordinate
            picPlan = nil
            picOff = nil
            picSession += 1
            picFirst = !picWithRoute
            picWithRoute = false
            picRetryAt = .distantPast
        }
        guard picTask == nil, Date() >= picRetryAt else { return }
        let kmh = speed * 3.6, wide = watchSettings.zoom == .near && kmh > (picWide ? 38 : 46)
        if wide != picWide {
            picWide = wide
            picPlan = nil
        }
        let geometry = pictureGeometry(wide: wide)
        let m = WatchTileGrid.metersPerDegree
        let center: CLLocationCoordinate2D
        let pictureHeading: Double
        let start: Double
        let fresh: Bool
        if let traveled, let wRoute = watchRoute {
            let lonM = max(10_000.0, cos(wRoute.origin.latitude * .pi / 180) * m)
            if picPlan == nil { picPlan = Self.picturePlan(for: wRoute, geometry: geometry) }
            picOff = nil
            guard let p = picPlan?.next(traveled: traveled, speed: speed, transferS: picTransferS) else { return }
            center = CLLocationCoordinate2D(latitude: wRoute.origin.latitude + p.center.y / m,
                                            longitude: wRoute.origin.longitude + p.center.x / lonM)
            pictureHeading = p.headingDeg
            start = p.start
            fresh = picPlan?.isFirst ?? true
        } else {
            // Off the route there is nothing to plan ahead: follow the rider.
            picPlan = nil
            if let old = picOff, location.distance(from: old.at) < 100 * geometry.metersPerPixel,
               WatchPicturePlan.difference(old.heading, heading) < 45 { return }
            picOff = (at: location, heading: heading)
            let ahead = geometry.centerAhead * geometry.metersPerPixel, rad = heading * .pi / 180
            let here = location.coordinate
            center = CLLocationCoordinate2D(latitude: here.latitude + cos(rad) * ahead / m,
                                            longitude: here.longitude + sin(rad) * ahead / (cos(here.latitude * .pi / 180) * m))
            pictureHeading = heading
            start = -1
            fresh = true
        }

        let firstNumber = nextPictureNumber(), session = picSession
        let style = watchSettings.hdMapStyle
        let coords = route?.coordinates ?? []
        let first = picFirst
        picSendAt = nil
        picTask = Task { [weak self] in
            defer { self?.picTask = nil }
            var number = firstNumber
            var sketch: WatchPictureRenderer.Output?
            if first {
                sketch = await WatchPictureRenderer.render(
                    center: center, headingDeg: pictureHeading, metersPerPixel: geometry.metersPerPixel,
                    width: geometry.width, height: geometry.height, style: style, route: coords, scale: WatchPictureRenderer.quickScale)
            }
            let began = Date()
            let picture = await WatchPictureRenderer.render(
                center: center, headingDeg: pictureHeading, metersPerPixel: geometry.metersPerPixel,
                width: geometry.width, height: geometry.height, style: style, route: coords)
            guard let self, session == self.picSession, self.lastImgCoord != nil, self.activeWatchRouteId != nil else { return }
            guard let picture else {
                await self.pictureFailed(number, session: session, why: "no map data")
                return
            }
            let drawnMs = Int(Date().timeIntervalSince(began) * 1000)
            // Drawn while the watch was still opening its map page.
            let waitBegan = Date()
            while !self.picReady, Date() < self.picFallbackAt, session == self.picSession, self.lastImgCoord != nil {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard session == self.picSession, self.lastImgCoord != nil else { return }
            if Date().timeIntervalSince(waitBegan) > 10 {
                // The rider may have moved on: draw it again for where they are now.
                self.lastImgCoord = nil
                return
            }
            func place(_ p: WatchPictureRenderer.Output, _ zoom: Int) -> String {
                Self.picturePlace(p, zoom: zoom, center: center, heading: pictureHeading, geometry: geometry, start: start)
            }
            if let sketch {
                let quick = WatchPicturePacker.messages(id: number, stream: sketch.stream, palette: sketch.palette,
                                                          place: place(sketch, WatchPictureRenderer.quickScale), fresh: fresh)
                let sent = await self.deliverPicture(number, quick, session: session)
                guard session == self.picSession, self.lastImgCoord != nil else { return }
                // Refused: the map page is not open yet. Try again soon.
                guard sent || self.picAnswer != nil else {
                    await self.pictureFailed(number, session: session, why: "QUICK")
                    return
                }
                self.picFirst = !sent
                self.watchLink.diag("quick picture P\(number) \(sketch.byteCount) B in \(quick.count) messages")
                number = self.nextPictureNumber()
            }
            let messages = WatchPicturePacker.messages(id: number, stream: picture.stream, palette: picture.palette,
                                                         place: place(picture, WatchPictureRenderer.fullScale), fresh: fresh && sketch == nil)
            let sendBegan = Date()
            let sent = await self.deliverPicture(number, messages, session: session)
            let sentMs = Int(Date().timeIntervalSince(sendBegan) * 1000)
            // A new route or setting came in meanwhile: this picture is no longer wanted.
            guard session == self.picSession, self.lastImgCoord != nil else { return }
            guard sent else {
                await self.pictureFailed(number, session: session, why: "SEND \(sentMs)ms")
                return
            }
            self.picFirst = false
            self.picTransferS = min(15, 0.6 * self.picTransferS + 0.4 * (Double(drawnMs + sentMs) / 1000))
            self.watchLink.diag("picture P\(number) \(picture.byteCount) B in \(messages.count) messages, drawn \(drawnMs) ms, sent \(sentMs) ms")
        }
    }

    private func pictureGeometry(wide: Bool) -> WatchPicturePlan.Geometry {
        let screen = WatchMapSnapshotter.screenSize(round: watchSettings.faceShape == .round)
        return WatchPicturePlan.Geometry(screenWidth: screen.w, screenHeight: screen.h,
                                         visibleHeightM: WatchMapSnapshotter.visibleHeightM(wide ? .medium : watchSettings.zoom))
    }

    private nonisolated static func picturePlace(_ p: WatchPictureRenderer.Output, zoom: Int, center: CLLocationCoordinate2D, heading: Double,
                                     geometry: WatchPicturePlan.Geometry, start: Double) -> String {
        String(format: "\"z\":%d,\"c\":[%.6f,%.6f],\"h\":%d,\"q\":%d,\"w\":%d,\"x\":%d,\"s\":%d",
               zoom, center.latitude, center.longitude, Int(heading.rounded()) % 360,
               Int((geometry.metersPerPixel * 1000).rounded()), p.width, p.height, Int(start))
    }

    /// The messages of a coarse first picture that go along with a route, so the watch's map page opens with a map.
    /// Empty when the street data is not at hand within a moment: the route must not wait for it.
    private func pictureWithRoute(_ wRoute: WatchRoute) async -> [String] {
        let geometry = pictureGeometry(wide: false)
        guard watchSettings.bigPictureMode, let plan = Self.picturePlan(for: wRoute, geometry: geometry) else { return [] }
        let m = WatchTileGrid.metersPerDegree, lonM = max(10_000.0, cos(wRoute.origin.latitude * .pi / 180) * m)
        var from = 0.0
        if let here = (lastLiveLocation ?? keepAlive.lastLocation)?.coordinate {
            let near = plan.nearest(to: .init(x: (here.longitude - wRoute.origin.longitude) * lonM,
                                              y: (here.latitude - wRoute.origin.latitude) * m))
            if near.distance < 60 { from = near.s }
        }
        let p = plan.picture(from: from)
        let center = CLLocationCoordinate2D(latitude: wRoute.origin.latitude + p.center.y / m,
                                            longitude: wRoute.origin.longitude + p.center.x / lonM)
        let style = watchSettings.hdMapStyle, coords = route?.coordinates ?? []
        let drawing = PictureDrawing()
        Task {
            drawing.output = await WatchPictureRenderer.render(
                center: center, headingDeg: p.headingDeg, metersPerPixel: geometry.metersPerPixel, width: geometry.width,
                height: geometry.height, style: style, route: coords, scale: WatchPictureRenderer.quickScale)
            drawing.finished = true
        }
        let deadline = Date().addingTimeInterval(1.5)
        while !drawing.finished, Date() < deadline { try? await Task.sleep(nanoseconds: 30_000_000) }
        guard let output = drawing.output else { return [] }
        return WatchPicturePacker.messages(id: nextPictureNumber(), stream: output.stream, palette: output.palette,
                                           place: Self.picturePlace(output, zoom: WatchPictureRenderer.quickScale, center: center,
                                                                    heading: p.headingDeg, geometry: geometry, start: p.start),
                                           fresh: true)
    }

    /// Where a drawing task leaves its result for someone who waits only so long.
    @MainActor private final class PictureDrawing {
        var output: WatchPictureRenderer.Output?
        var finished = false
    }

    /// Goes up for ever, so the watch can tell a new picture from a late message of an old one.
    private func nextPictureNumber() -> Int {
        picNumber += 1
        UserDefaults.standard.set(picNumber, forKey: "watch.picNumber")
        return picNumber
    }

    /// Sends a picture and gives the watch time to say that it shows it or what it misses: it unpacks more slowly than
    /// messages arrive. Its answer often gets lost (206 while the iPhone is sending), and every message was confirmed
    /// as delivered, so silence counts as shown.
    private func deliverPicture(_ number: Int, _ messages: [String], session: Int) async -> Bool {
        picSendAt = Date()
        picAnswer = nil
        picWanted = nil
        guard await watchLink.sendPicture(messages, tag: "P\(number)") else { return false }
        var deadline = Date().addingTimeInterval(3)
        // `lastImgCoord` is nil once a new route or setting makes this picture useless.
        while Date() < deadline, lastImgCoord != nil, session == picSession {
            if let answer = picAnswer, answer.id == number { return answer.ok }
            if let wanted = picWanted, wanted.id == number {
                picWanted = nil
                // Piece 0 is the second message; -1 asks for the first one.
                let again = wanted.messages.filter { $0 >= -1 && $0 + 1 < messages.count }.map { messages[$0 + 1] }
                watchLink.diag("picture P\(number): the watch asks for \(again.count) messages again")
                if !again.isEmpty, !(await watchLink.sendPicture(again, tag: "P\(number)+")) { return false }
                deadline = Date().addingTimeInterval(3.5)
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return lastImgCoord != nil && session == picSession
    }

    /// Plans the same picture again after a short pause and tells the watch's log why.
    private func pictureFailed(_ number: Int, session: Int, why: String) async {
        if session == picSession {
            picPlan?.undo()
            picOff = nil
            picRetryAt = Date().addingTimeInterval(picFirst ? 1 : 4)
        }
        watchLink.diag("picture P\(number) failed: \(why)")
        await watchLink.sendNote("{\"t\":\"dbg\",\"m\":\"P\(number) \(why)\"}")
    }

    private static func picturePlan(for wRoute: WatchRoute, geometry: WatchPicturePlan.Geometry) -> WatchPicturePlan? {
        guard wRoute.route.count >= 2 else { return nil }
        // `cum` keeps the route's own measure (110 540 m per degree), which the position packets use too.
        var cum = [0.0]
        for i in 1..<wRoute.route.count {
            cum.append(cum[i - 1] + hypot(Double(wRoute.route[i][0] - wRoute.route[i - 1][0]),
                                          Double(wRoute.route[i][1] - wRoute.route[i - 1][1])))
        }
        let line = wRoute.route.map {
            WatchPicturePlan.Point(x: Double($0[0]), y: Double($0[1]) * WatchTileGrid.metersPerDegree / 110_540)
        }
        return WatchPicturePlan(line: line, cum: cum, geometry: geometry)
    }

    /// Updates live iPhone HUD metrics (speed, speed limit, next 2 turns, ETA, and upcoming traffic light / camera / zone alert).
    func updatePhoneHud(at location: CLLocation) {
        currentSpeedKmh = max(0, Int((location.speed > 0 ? location.speed * 3.6 : 0).rounded()))
        guard let route, route.coordinates.count >= 2 else { return }

        let total = max(1, route.distance)
        if let wRoute = watchRoute, wRoute.route.count >= 2,
           let snap = WatchPacker.snapPoint(WatchPacker.project(location.coordinate, origin: wRoute.origin), to: wRoute.route) {
            var cum = [Double](repeating: 0, count: wRoute.route.count)
            for i in 1..<wRoute.route.count {
                cum[i] = cum[i - 1] + hypot(Double(wRoute.route[i][0] - wRoute.route[i - 1][0]),
                                            Double(wRoute.route[i][1] - wRoute.route[i - 1][1]))
            }
            let traveledM = cum[min(snap.seg, cum.count - 1)] +
                hypot(snap.x - Double(wRoute.route[min(snap.seg, wRoute.route.count - 1)][0]),
                      snap.y - Double(wRoute.route[min(snap.seg, wRoute.route.count - 1)][1]))
            let routeLen = max(1, cum.last ?? total)
            remainingDistance = max(0, routeLen - traveledM)
            remainingDuration = route.duration * (remainingDistance / routeLen)

            if !wRoute.speeds.isEmpty {
                currentSpeedLimit = WatchPacker.speedLimitInfo(at: traveledM, speeds: wRoute.speeds).sl
            }
            if let idx = wRoute.turns.firstIndex(where: { cum[min(max(0, $0.at), cum.count - 1)] > traveledM + 5.0 }) {
                let wt = wRoute.turns[idx]
                let turnS = cum[min(max(0, wt.at), cum.count - 1)]
                distanceToTurn = max(0, turnS - traveledM)
                activeTurn = idx < route.turns.count ? route.turns[idx] : RouteTurn(direction: wt.direction, distance: distanceToTurn, street: wt.street, location: location.coordinate)
                if idx + 1 < wRoute.turns.count {
                    let wt2 = wRoute.turns[idx + 1]
                    nextTurn = (idx + 1) < route.turns.count ? route.turns[idx + 1] : RouteTurn(direction: wt2.direction, distance: 0, street: wt2.street, location: location.coordinate)
                } else {
                    nextTurn = nil
                }
            } else if let last = route.turns.last {
                activeTurn = last
                nextTurn = nil
                distanceToTurn = remainingDistance
            }
        } else {
            remainingDistance = route.distance
            remainingDuration = route.duration
            activeTurn = route.turns.first
            nextTurn = route.turns.count > 1 ? route.turns[1] : nil
            distanceToTurn = route.turns.first?.distance ?? route.distance
        }

        // Find the closest upcoming traffic light, speed camera, or key zone (school/market/hospital) within 320 m.
        let here = CLLocation(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
        let heading = location.course >= 0 ? location.course : nil
        var best: (priority: Int, dist: Double, alert: UpcomingRoadAlert)?

        func consider(kind: UpcomingRoadAlert.Kind, priority: Int, title: String, coord: CLLocationCoordinate2D, maxDist: Double) {
            let d = here.distance(from: CLLocation(latitude: coord.latitude, longitude: coord.longitude))
            guard d >= 12 && d <= maxDist else { return }
            if let h = heading {
                let brg = Self.bearingDeg(from: location.coordinate, to: coord)
                if Self.angleDiffDeg(h, brg) > 75 { return }
            }
            let cand = UpcomingRoadAlert(kind: kind, title: title, distanceMeters: Int(d.rounded()))
            if let cur = best {
                if priority < cur.priority || (priority == cur.priority && d < cur.dist) {
                    best = (priority, d, cand)
                }
            } else {
                best = (priority, d, cand)
            }
        }

        for sig in mapSignals {
            if sig.kind == .speedCamera {
                consider(kind: .speedCamera, priority: 0, title: L("Camera giao thông", "Speed camera"), coord: sig.location, maxDist: 380)
            } else {
                consider(kind: .trafficLight, priority: 1, title: L("Đèn giao thông", "Traffic light"), coord: sig.location, maxDist: 280)
            }
        }
        for pl in mapPlaces {
            switch pl.kind {
            case "s": consider(kind: .school, priority: 2, title: pl.name, coord: pl.location, maxDist: 220)
            case "m": consider(kind: .market, priority: 2, title: pl.name, coord: pl.location, maxDist: 220)
            case "h": consider(kind: .hospital, priority: 2, title: pl.name, coord: pl.location, maxDist: 240)
            case "a": consider(kind: .residential, priority: 3, title: L("Khu vực \(pl.name)", "\(pl.name) area"), coord: pl.location, maxDist: 260)
            default: break
            }
        }
        upcomingAlert = best?.alert

        if isPhoneNavActive, let turn = activeTurn {
            let turnIdx = route.turns.firstIndex(where: { $0.location.latitude == turn.location.latitude && $0.location.longitude == turn.location.longitude }) ?? 0
            VoiceGuidance.shared.update(turnIndex: turnIdx, turn: turn, distanceMeters: distanceToTurn)
            LiveActivityManager.shared.sync(
                destination: destinationName,
                direction: turn.direction,
                distanceMeters: distanceToTurn,
                streetName: turn.street,
                remainingMeters: remainingDistance,
                remainingSeconds: remainingDuration,
                speedLimit: currentSpeedLimit
            )
        }
    }

    /// Extracts speed-limit sign positions along `watchRoute` whenever the posted limit changes.
    private static func extractSpeedSigns(from wRoute: WatchRoute) -> [MapSpeedSign] {
        guard wRoute.route.count >= 2, !wRoute.speeds.isEmpty else { return [] }
        var cum = [Double](repeating: 0, count: wRoute.route.count)
        for i in 1..<wRoute.route.count {
            cum[i] = cum[i - 1] + hypot(Double(wRoute.route[i][0] - wRoute.route[i - 1][0]),
                                        Double(wRoute.route[i][1] - wRoute.route[i - 1][1]))
        }
        let cosLat = max(0.1, cos(wRoute.origin.latitude * .pi / 180))
        func coordAt(_ distM: Double) -> CLLocationCoordinate2D {
            var idx = 0
            while idx + 1 < cum.count && cum[idx + 1] < distM { idx += 1 }
            let segLen = max(1, cum[min(idx + 1, cum.count - 1)] - cum[idx])
            let t = max(0, min(1, (distM - cum[idx]) / segLen))
            let a = wRoute.route[idx]
            let b = wRoute.route[min(idx + 1, wRoute.route.count - 1)]
            let x = Double(a[0]) + Double(b[0] - a[0]) * t
            let y = Double(a[1]) + Double(b[1] - a[1]) * t
            return CLLocationCoordinate2D(
                latitude: wRoute.origin.latitude + y / 110_540.0,
                longitude: wRoute.origin.longitude + x / (cosLat * 111_320.0)
            )
        }
        var signs: [MapSpeedSign] = []
        var lastLimit = -1
        var lastDist = -999.0
        for seg in wRoute.speeds where seg.count >= 3 {
            let startM = Double(seg[0])
            let lim = seg[2]
            guard lim > 0 else { continue }
            if lim != lastLimit || startM - lastDist >= 1200 {
                signs.append(MapSpeedSign(limit: lim, location: coordAt(startM)))
                lastLimit = lim
                lastDist = startM
            }
        }
        return signs
    }

    private static func bearingDeg(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Double {
        let lat1 = a.latitude * .pi / 180, lat2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180 / .pi
        return (deg + 360).truncatingRemainder(dividingBy: 360)
    }

    private static func angleDiffDeg(_ a: Double, _ b: Double) -> Double {
        var d = abs(a - b).truncatingRemainder(dividingBy: 360)
        if d > 180 { d = 360 - d }
        return d
    }

    func clear() {
        guidance.stop()
        VoiceGuidance.shared.stop()
        VoiceGuidance.shared.reset()
        LiveActivityManager.shared.end()
        endWatchTrip()
        routeTask?.cancel()
        appleTask?.cancel()
        signalsTask?.cancel()
        pendingSend = false
        destination = nil
        destinationName = ""
        route = nil
        setAlternatives([])
        watchRoute = nil
        phoneNavStarted = false
        mapSignals = []
        mapSpeedSigns = []
        mapPlaces = []
        mapAlertsVersion += 1
        activeTurn = nil
        nextTurn = nil
        upcomingAlert = nil
        currentSpeedLimit = 0
        distanceToTurn = 0
        remainingDistance = 0
        remainingDuration = 0
        routeVersion += 1
        sendStatus = nil
        errorText = nil
        searchText = ""
        results = []
    }

    /// `heading`: the rider's direction (degrees) so a reroute keeps going ahead.
    /// `isReroute`: off route mid-trip; retries on network errors and does not wait long for map detail.
    func recalculate(from location: CLLocation?, thenSend: Bool = false,
                     heading: Double? = nil, isReroute: Bool = false) {
        guard let destination else { return }
        guard let start = startPoint(location, destination: destination) else {
            route = nil
            setAlternatives([])
            watchRoute = nil
            routeVersion += 1
            errorText = L("Chưa có vị trí của bạn. Hãy bật quyền Vị trí cho GoVia trong Cài đặt rồi thử lại.", "Your location is not available. Allow Location for GoVia in Settings and try again.")
            return
        }
        let mode = self.mode
        routeTask?.cancel()
        appleTask?.cancel()
        isRouting = true
        pendingSend = false
        errorText = nil
        if !isReroute {
            sendStatus = nil   // keep "the watch is off route, finding a new route..."
            watchRoute = nil   // on reroute, keep old watchRoute alive until the new one is ready
        }

        routeTask = Task {
            do {
                // A new trip offers a few routes to choose from; a reroute mid-trip takes the
                // best one at once (keeping the rider's heading), since nobody is looking at the phone.
                let results: [RouteResult]
                if isReroute {
                    results = [try await routeWithRetry(from: start, to: destination, mode: mode,
                                                        heading: heading, attempts: 3)]
                } else {
                    results = try await routing.routes(from: start, to: destination, mode: mode)
                }
                if Task.isCancelled { return }
                setAlternatives(results)
                isRouting = false
                if !isReroute {
                    let version = alternativesVersion
                    appleTask = Task { await addAppleRoutes(from: start, to: destination, mode: mode, version: version) }
                }
                await prepare(results[0], mode: mode, thenSend: thenSend, isReroute: isReroute)
            } catch {
                if Task.isCancelled { return }
                isRouting = false
                errorText = error.localizedDescription
                if isReroute {
                    // Revert from "searching" (2) back to "off-route way-back" (1) so watch never gets stuck.
                    if offState == 2 { offState = 1 }
                    pendingRerouteClassification = false
                    sendStatus = L("Chưa tìm được đường mới (\(error.localizedDescription)). Đồng hồ vẫn chỉ đường quay lại tuyến cũ và sẽ hỏi lại.",
                                   "No new route yet (\(error.localizedDescription)). The watch keeps guiding you back to the route and will ask again.")
                }
            }
        }
    }

    /// The rider picked another of the offered routes: show it and pack it for the watch.
    func selectRoute(_ index: Int) {
        guard alternatives.indices.contains(index), index != selectedRoute, !isRouting else { return }
        selectedRoute = index
        routeTask?.cancel()
        pendingSend = false
        watchRoute = nil
        sendStatus = nil
        let result = alternatives[index]
        let mode = self.mode
        routeTask = Task { await prepare(result, mode: mode, thenSend: false, isReroute: false) }
    }

    /// Apple Maps' routes, followed on OpenStreetMap roads, join the choices if they differ from
    /// the ones shown. The rider's current choice stays selected; nothing is sent on its own.
    private func addAppleRoutes(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D,
                                mode: TravelMode, version: Int) async {
        let paths = await AppleRoutePlanner.paths(from: start, to: end)
        var extra: [RouteResult] = []
        for path in paths.prefix(3) {
            if Task.isCancelled { return }
            // Same way as a route already offered: no need to ask OSRM.
            if (alternatives + extra).contains(where: { AppleRoutePlanner.isSame($0.coordinates, path) }) { continue }
            let vias = AppleRoutePlanner.viaPoints(path)
            guard !vias.isEmpty,
                  var followed = try? await routing.route(from: start, to: end, via: vias, mode: mode),
                  AppleRoutePlanner.follows(followed, path: path) else { continue }
            followed.source = .apple
            extra.append(followed)
        }
        guard !Task.isCancelled, version == alternativesVersion, !extra.isEmpty else { return }
        let selectedId = alternatives.indices.contains(selectedRoute) ? alternatives[selectedRoute].id : nil
        let merged = RoutingService.filterReasonableAlternatives(
            AppleRoutePlanner.merge(alternatives, adding: extra, selectedId: selectedId)
        )
        guard merged.map(\.id) != alternatives.map(\.id) else { return }
        alternatives = merged
        selectedRoute = merged.firstIndex { $0.id == selectedId } ?? 0
        alternativesVersion += 1
    }

    private func setAlternatives(_ results: [RouteResult]) {
        alternatives = results
        selectedRoute = 0
        alternativesVersion += 1
    }

    /// Shows `result` as the route, then packs it with the map around it for the watch.
    private func prepare(_ result: RouteResult, mode: TravelMode, thenSend: Bool, isReroute: Bool) async {
        route = result
        routeVersion += 1
        guidance.replace(route: result)
        simulator.configure(route: result)

        // The route alone is enough to navigate: allow sending right away,
        // then add the surrounding roads for the watch map when Overpass answers.
        if watchSettings.bigPictureMode, let start = result.coordinates.first {
            // Have the street data for the first picture at hand before the user taps Send.
            Task { _ = await RoadsService.areaFeatures(center: start, halfMeters: 450) }
        }
        let name = destinationName
        func pack(_ features: MapFeatures) -> WatchRoute? {
            var packed = WatchPacker.build(route: result, features: features)
            packed?.destinationName = name
            packed?.mode = mode.rawValue
            packed?.wristOffsetDeg = watchSettings.wristOffsetDeg
            if let p = packed, p.speeds.isEmpty, !features.roads.isEmpty {
                packed?.speeds = WatchPacker.inferredSpeedLimits(along: p.route, roads: features.roads, origin: p.origin)
            }
            return packed
        }
        mapPending = true
        watchRoute = pack(MapFeatures())
        let features: MapFeatures
        if isReroute {
            // The rider is waiting off route: cap tile wait to 1.8 s so the new route reaches the watch fast.
            features = await featuresQuickly(along: result.coordinates, seconds: 1.8) ?? lastFeatures
        } else {
            do {
                features = try await roadsService.features(along: result.coordinates)
                watchLink.diag("roads \(features.roads.count) water \(features.water.count)")
            } catch {
                features = MapFeatures()
                watchLink.diag("roads failed: \(error.localizedDescription)")
            }
        }
        mapPending = false
        if Task.isCancelled { return }
        if !features.roads.isEmpty { lastFeatures = features }
        if !features.places.isEmpty || !features.signals.isEmpty {
            mapPlaces = features.places.filter { ["m", "s", "h", "p", "a"].contains($0.kind) }
            if !features.signals.isEmpty {
                mapSignals = RoadsService.deduplicateSignals(features.signals)
            }
            mapAlertsVersion += 1
        }
        if features.signals.isEmpty {
            signalsTask?.cancel()
            let coords = result.coordinates
            signalsTask = Task { [weak self] in
                guard let self else { return }
                let fetched = await self.roadsService.trafficSignals(along: coords)
                guard !Task.isCancelled, !fetched.isEmpty else { return }
                self.mapSignals = fetched
                self.mapAlertsVersion += 1
            }
        }
        if !features.roads.isEmpty || !features.water.isEmpty, let full = pack(features) {
            watchRoute = full
            mapSpeedSigns = Self.extractSpeedSigns(from: full)
            mapAlertsVersion += 1
        }
        if isReroute, pendingRerouteClassification, let newRoute = watchRoute {
            pendingRerouteClassification = false
            let dev = deviationOrigin ?? result.coordinates.first ?? newRoute.origin
            let classified = WatchPacker.classifyReroute(
                oldCoords: previousRouteCoords,
                newCoords: result.coordinates,
                newOrigin: newRoute.origin,
                deviationOrigin: dev
            )
            rerouteCase = classified
            offConsecutive = 0
            offSince = nil
            onNewRouteConsecutive = 0
            sentGreyZ = nil
            switch classified {
            case .rejoinOldRoute(let anchor, let grey):
                offState = 1
                currentAnchor = anchor
                currentGreyZ = WatchPacker.encodeDeltaPath(grey)
                caseBStartedAt = nil
            case .branchNewDirection(let anchor):
                offState = 1
                currentAnchor = anchor
                currentGreyZ = nil
                caseBStartedAt = Date()
            }
        } else if !isReroute {
            resetOffRouteState()
        }
        if (thenSend || sendWhenMapReady) && watchRoute != nil {
            sendWhenMapReady = false
            sendToWatch()
        }
    }

    /// Network errors are retried (the rider may be in a dead spot); a wrong route answer is not.
    private func routeWithRetry(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D,
                                mode: TravelMode, heading: Double?, attempts: Int) async throws -> RouteResult {
        var attempt = 1
        while true {
            do {
                return try await routing.route(from: start, to: end, mode: mode, heading: heading)
            } catch is URLError where attempt < attempts {
                attempt += 1
                try await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }

    private func featuresQuickly(along coordinates: [CLLocationCoordinate2D], seconds: Double) async -> MapFeatures? {
        let service = roadsService
        return await withTaskGroup(of: MapFeatures?.self) { group in
            group.addTask { try? await service.features(along: coordinates) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Immediately pushes the latest watch settings (`{"t":"cfg",...,"wo":...}`) and refreshes live `pos`/`vp`.
    func syncWatchSettingsNow() {
        guard watchLink.canUse, !isSending else { return }
        let msg = watchSettings.message
        Task {
            if await watchLink.sendLive([msg]) {
                watchSettings.markSynced()
            }
            if activeWatchRouteId != nil, let loc = lastLiveLocation ?? keepAlive.lastLocation {
                lastViewportCenter = nil
                lastImgCoord = nil
                lastImgSentAt = .distantPast
                imgRenderTask?.cancel()
                imgRenderTask = nil
                watchLink.clearPendingImageChunks()
                streamWatchLocation(loc, force: true)
            }
        }
    }

    func sendToWatch() {
        guard let watchRoute else { return }
        guard ProStore.shared.hasProAccess else {
            ProStore.shared.showPaywall = true
            return
        }
        // Roads for the watch map are still loading: send as soon as they are here.
        if mapPending {
            sendWhenMapReady = true
            sendStatus = L("Đang tải đường phố cho bản đồ đồng hồ, sẽ gửi ngay sau đó...", "Loading roads for the watch map, sending right after...")
            return
        }
        // Two sends at once would interleave their packets on the watch and break both routes.
        if isSending {
            pendingSend = true
            return
        }
        routeCounter += 1
        VoiceGuidance.shared.reset()
        let routeId = routeCounter
        // Settings go first so the watch applies the theme and zoom before drawing the route;
        // slimMessages sends a tiny initial payload (~5-8 packets, <1.5 s) so long routes never OOM
        // the watch, and {"t":"done"} triggers immediate start while live `pos`+`vp` stream ahead.
        let messages = [watchSettings.message] + WatchPacker.slimMessages(for: watchRoute, routeId: routeId, roadDetail: watchSettings.roadDetail.rawValue) + ["{\"t\":\"done\",\"id\":\(routeId)}"]
        let bytes = messages.reduce(0) { $0 + $1.utf8.count }
        func count(_ kind: String) -> Int { messages.filter { $0.hasPrefix("{\"t\":\"" + kind + "\"") }.count }
        watchLink.diag("packets total \(messages.count) roads \(count("roads")) water \(count("water")) names \(count("names"))")
        isSending = true
        // The watch opens its map page again for this route and says when it is ready.
        picReady = false
        picWithRoute = false
        picFallbackAt = .distantFuture
        // Cancel any in-flight HD map snapshot or queued BLE image chunks BEFORE sending the new route/reroute.
        imgRenderTask?.cancel()
        imgRenderTask = nil
        watchLink.clearPendingImageChunks()
        lastImgCoord = nil
        lastImgSentAt = .distantPast
        lastImgOffState = -1
        let useWatch = watchLink.canUse
        // The watch acks right after "end", often while map detail is still being sent.
        awaitingAck = routeId
        Task {
            do {
                if useWatch {
                    // The first map picture goes right before the closing "done".
                    let firstPicture = await pictureWithRoute(watchRoute)
                    let report = try await watchLink.send(Array(messages.dropLast()) + firstPicture + Array(messages.suffix(1)))
                    picWithRoute = !firstPicture.isEmpty && report.extrasFailed == 0
                    if report.sent > 0 { watchSettings.markSynced() }
                    if report.routeDelivered {
                        activeWatchRouteId = routeId
                        if !picReady { picFallbackAt = Date().addingTimeInterval(2.5) }
                        lastViewportCenter = nil
                        lastImgCoord = nil
                        lastImgSentAt = .distantPast
                        imgRenderTask?.cancel()
                        imgRenderTask = nil
                        watchLink.clearPendingImageChunks()
                        keepAlive.start(expectedSeconds: route?.duration ?? 3600)
                        startLiveBeacon()
                        // Give the watch 600 ms to finish saveRoute -> router.replace('nav') before firing live pos/vp.
                        Task { [weak self] in
                            try? await Task.sleep(nanoseconds: 600_000_000)
                            guard let self, self.activeWatchRouteId == routeId else { return }
                            if let loc = self.lastLiveLocation ?? self.keepAlive.lastLocation {
                                self.streamWatchLocation(loc, force: true)
                            }
                        }
                    }
                    let missing = report.extrasFailed == 0 ? "" : L(" (thiếu \(report.extrasFailed) gói chi tiết bản đồ)", " (\(report.extrasFailed) map detail packets missing)")
                    if lastAckedId == routeId || report.extrasFailed == 0 {
                        // Code 207 on every packet already proves the watch WearEngine delivered them to GoVia.
                        lastAckedId = routeId
                        sendStatus = L("Đã chuyển lộ trình sang đồng hồ (\(messages.count) gói, \(Self.kb(bytes)))", "Route delivered to watch (\(messages.count) packets, \(Self.kb(bytes)))") + missing + "."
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
            if pendingSend {
                pendingSend = false
                sendToWatch()
            }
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

/// Decides whether a reroute request starts a new route calculation.
struct RerouteGate {
    /// While a reroute is still running, new requests are ignored for this long.
    var busyInterval: TimeInterval = 20
    private(set) var lastStart: Date?

    /// `routeId` is the route the watch is on; an older id than the last one sent is stale.
    mutating func shouldStart(routeId: Int?, currentId: Int, busy: Bool, now: Date) -> Bool {
        if let routeId, routeId < currentId { return false }
        if busy, let lastStart, now.timeIntervalSince(lastStart) < busyInterval { return false }
        lastStart = now
        return true
    }
}

/// The trip the watch is navigating, saved so a reroute can still be answered after iOS restarted the app.
struct ActiveTrip {
    var destination: CLLocationCoordinate2D
    var name: String
    var mode: TravelMode

    private static let key = "activeTrip"
    /// Older than this, the trip is surely over.
    static let maxAge: TimeInterval = 6 * 3600

    static func save(destination: CLLocationCoordinate2D?, name: String, mode: TravelMode,
                     defaults: UserDefaults = .standard, now: Date = Date()) {
        guard let destination else { return }
        defaults.set(["lat": destination.latitude, "lon": destination.longitude, "name": name,
                      "mode": mode.rawValue, "at": now.timeIntervalSince1970], forKey: key)
    }

    static func load(defaults: UserDefaults = .standard, now: Date = Date()) -> ActiveTrip? {
        guard let d = defaults.dictionary(forKey: key),
              let lat = d["lat"] as? Double, let lon = d["lon"] as? Double,
              let at = d["at"] as? Double, now.timeIntervalSince1970 - at < maxAge
        else { return nil }
        return ActiveTrip(destination: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                          name: d["name"] as? String ?? "",
                          mode: TravelMode(rawValue: d["mode"] as? String ?? "") ?? .moto)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
