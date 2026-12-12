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
    /// From "Send to watch" until the watch has its first map picture (big picture mode).
    @Published var watchMapLoading = false
    /// A region whose offline map is worth offering (motorbike routes are best with it); asked once per region.
    @Published var offerOfflineRegion: OfflineMapManager.RegionID?
    @Published var isSending = false

    private let routing = RoutingService()
    /// Off the route the rider is waiting: a hanging request is given up and asked again much sooner.
    private let quickRouting = RoutingService(timeout: 7)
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
    private var lastImgSentAt: Date = .distantPast
    private var lastImgCoord: CLLocationCoordinate2D?
    /// "Ảnh lớn" mode: what was sent for this route, the last picture sent while off the route, and the send in progress.
    private var picPlan: WatchPicturePlan?
    private var picOff: (at: CLLocation, heading: Double)?
    private var picTask: Task<Void, Never>?
    /// The rider's latest place on the route and speed, for drawing the next picture while one is on its way.
    private var picLastTraveled: Double?
    private var picLastSpeed = 0.0
    /// Until the rider has once been on the route: the route can start on a road beside the one they are on.
    private var joinedRoute = false
    /// Goes up whenever older pictures stop being valid (new route, changed settings).
    private var picSession = 0
    /// The watch shows no picture yet: send the small one (`Geometry.first`) ahead of the full one.
    private var picFirst = true
    /// The first picture went along with the route, so the watch's map page opens with it.
    private var picWithRoute = false
    /// The first picture of the route on screen. It goes to the watch's home page before the user taps Send.
    private var early: EarlyPicture?
    private var earlyTask: Task<Void, Never>?
    private var picNumber = UserDefaults.standard.integer(forKey: "watch.picNumber")
    /// Measured time to draw and send one picture.
    /// About what 1.0.67 needs per picture: drawing, sending and unpacking on the watch.
    private var picTransferS = 9.0
    /// The watch's answer to the picture on its way: shown or not, and the messages it wants again.
    /// What the watch said last about a picture. state: 1 = ready, 0 = not yet (missing: messages to send again, -1 is the
    /// first one), -1 = it does not have it.
    private var picReport: (id: Int, state: Int, missing: [Int])?
    /// The picture `deliverPicture` is busy with, and the latest ones sent: the watch may speak about them later.
    private var picInWork = 0
    private var picRecent: [(id: Int, messages: [String], start: Double)] = []
    /// Riding fast with the map zoomed in: pictures show more road, or they could not keep up.
    private var picWide = false
    /// The watch's map page said it can take pictures. Anything sent before that is lost: the page is still opening.
    private var picReady = false
    /// That message can get lost, and watch versions before 1.0.62 never send it: start anyway at this time.
    private var picFallbackAt = Date.distantFuture
    /// When the picture on its way started to go out (nil = still being drawn).
    private var picSendAt: Date?
    private var picRetryAt = Date.distantPast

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

    /// Keeps the link to the watch up while the app is on screen.
    func appActive(_ active: Bool) { watchLink.setActive(active) }

    init() {
        watchLink.onWatch = { [weak self] name in self?.watchSettings.watchFound(named: name) }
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
            // The answer to a route can get lost; this says the same.
            if let id = object["id"] as? Int, id == awaitingAck { lastAckedId = id }
            // It has the picture that came along with the route; the full one follows on its own.
            if let held = object["p"] as? Int, held > 0 { return }
            if picTask != nil {
                // Still being drawn, or just sent, or still being asked about: that one will do. A `rdy` can come late,
                // from before the picture's first message reached the page.
                guard picInWork == 0, let sentAt = picSendAt, Date().timeIntervalSince(sentAt) > 2.5 else { return }
            }
            picWithRoute = false
            lastImgCoord = nil
            watchLink.clearPendingImageChunks()
            if let loc = lastLiveLocation ?? keepAlive.lastLocation { streamWatchLocation(loc, force: true) }
        case "pok":
            // Watch versions before 1.0.65 say this and `pre` by themselves.
            if let id = object["id"] as? Int { pictureReport(id, state: (object["e"] as? Int ?? 0) == 0 ? 1 : -1, missing: []) }
        case "pre":
            if let id = object["id"] as? Int, let list = object["m"] as? [Int] { pictureReport(id, state: 0, missing: list) }
        case "st":
            // Watch 1.0.75 and later add where the time of a finished picture went (k), for the log.
            if let id = object["id"] as? Int, let k = object["k"] as? String {
                // "all ms, unpacking ms, writing ms, writes, writes that never answered, times memory ran short"
                let v = k.split(separator: ",").compactMap { Double($0) }
                if v.count == 6 {
                    let s = { (ms: Double) in String(format: "%.1f s", ms / 1000) }
                    watchLink.diag("watch P\(id): \(s(v[0])) in all, unpack \(s(v[1])), write \(s(v[2])) in \(Int(v[3])) writes"
                                   + (v[4] > 0 ? ", \(Int(v[4])) hung" : "") + (v[5] > 0 ? ", memory short \(Int(v[5]))x" : ""))
                }
            }
            if let id = object["id"] as? Int { pictureReport(id, state: object["e"] as? Int ?? -1, missing: object["m"] as? [Int] ?? []) }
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
                let center = near ?? Self.defaultStart
                // The downloaded place file (Overture: shops, cafés... OpenStreetMap often lacks) and Photon together;
                // an address (house number first) is Photon's strength, so it leads then.
                async let offline = OfflinePlaces.shared.search(text, near: center)
                var photon: [Place] = []
                var photonError: Error?
                do { photon = try await search.search(text, near: center) } catch { photonError = error }
                let local = await offline
                let addressFirst = text.trimmingCharacters(in: .whitespaces).first?.isNumber == true
                results = OfflinePlaces.merge(addressFirst ? [photon, local] : [local, photon])
                if results.isEmpty, let photonError { throw photonError }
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
        watchMapLoading = false
        simulator.stop()
        watchNavigating = false
        activeWatchRouteId = nil
        lastViewportCenter = nil
        lastImgCoord = nil
        lastImgSentAt = .distantPast
        watchLink.clearPendingImageChunks()
        liveBeaconTask?.cancel()
        liveBeaconTask = nil
        resetOffRouteState()
        keepAlive.stop()
        ActiveTrip.clear()
    }

    private func resetOffRouteState() {
        joinedRoute = false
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
    /// - Fast off-route (1-2 s), auto-reroute (>= 2.5 s, > 40 m or turned off, 6 s cooldown), and Case A / Case B recovery.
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
            // Before the rider has been on the route once, they are on their way to its start: the routing can begin it
            // on a road next to theirs. Shown at the start, never taken for a wrong turn.
            var approaching = false
            if !joinedRoute {
                // More than 100 m from the route is off it, as anywhere else: a new route is asked from where they are.
                if snap.dist <= 15 { joinedRoute = true } else if snap.dist <= 100 && traveledM < 150 { approaching = true }
            }
            snappedTraveledM = approaching ? 0 : Int(traveledM.rounded())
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
                // Standing still near the route is GPS noise, not a wrong turn: until 1.0.67 it rerouted every few seconds
                // at the start, and each new route started the first watch picture over, so the map never came.
                let standing = approaching || (speedKmh < 6 && offState == 0 && snap.dist <= 80)
                if standing {
                    offConsecutive = 0
                } else if acc <= 25 && snap.dist > 22 {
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
                    // Riding away from the road in another direction is a wrong turn, not poor GPS.
                    let turnedOff = snap.dist > 28 && speedKmh >= 7 && location.course >= 0
                        && Self.angleDiffDeg(location.course, snap.headingDeg) > 50
                    if (snap.dist > 55 || offElapsed >= 2.5 || (offConsecutive >= 2 && (snap.dist > 40 || turnedOff))),
                       offState != 2,
                       !isRouting,
                       now.timeIntervalSince(lastAutoRerouteAt) >= 6.0,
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
        // Without a course (standing still) the watch gets the road's direction, as the picture is drawn with it.
        let watchHeading = lockedHeading ?? (location.course >= 0 && speedKmh >= 1 ? nil : snappedHeadingDeg.map { Int($0.rounded()) % 360 })
        let posPacket = WatchPacker.positionMessage(
            location: location,
            routeId: routeId,
            seq: posSeq,
            lockedHeading: watchHeading,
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
        // or when `grey` overlay changes. Not needed where the map comes as pictures or there is none.
        let greyChanged = currentGreyZ != sentGreyZ
        if !watchSettings.textOnly, !watchSettings.bigPictureMode, let origin = watchRoute?.origin {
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
        picLastTraveled = traveled
        picLastSpeed = speed
        // `lastImgCoord` is cleared on a new route and on changed settings.
        if lastImgCoord == nil {
            lastImgCoord = location.coordinate
            picPlan = nil
            picOff = nil
            picSession += 1
            picFirst = !picWithRoute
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
        let side: Double
        let start: Double
        let fresh: Bool
        let road: PictureRoad
        if let traveled, let wRoute = watchRoute {
            let lonM = max(10_000.0, cos(wRoute.origin.latitude * .pi / 180) * m)
            if picPlan == nil { picPlan = Self.picturePlan(for: wRoute, geometry: geometry, tiltDeg: Double(watchSettings.wristOffsetDeg)) }
            picOff = nil
            guard let p = picPlan?.next(traveled: traveled, speed: speed, transferS: picTransferS) else { return }
            center = CLLocationCoordinate2D(latitude: wRoute.origin.latitude + p.center.y / m,
                                            longitude: wRoute.origin.longitude + p.center.x / lonM)
            pictureHeading = p.headingDeg
            side = p.side
            start = p.start
            // The picture that came with the route may still be unpacked: it stays.
            fresh = (picPlan?.isFirst ?? true) && !picWithRoute
            road = pictureRoad(wRoute, plan: picPlan, picture: p)
        } else {
            // Off the route there is nothing to plan ahead: follow the rider.
            picPlan = nil
            if let old = picOff, location.distance(from: old.at) < 100 * geometry.metersPerPixel,
               WatchPicturePlan.difference(old.heading, heading) < 45 { return }
            picOff = (at: location, heading: heading)
            pictureHeading = WatchPicturePlan.turned(heading, by: Double(watchSettings.wristOffsetDeg))
            let ahead = geometry.centerAhead * geometry.metersPerPixel, rad = pictureHeading * .pi / 180
            let here = location.coordinate
            center = CLLocationCoordinate2D(latitude: here.latitude + cos(rad) * ahead / m,
                                            longitude: here.longitude + sin(rad) * ahead / (cos(here.latitude * .pi / 180) * m))
            side = 0
            start = -1
            fresh = true
            road = PictureRoad(passed: [], ahead: route?.coordinates ?? [])
        }
        // The first picture went along with the route: see to it that it got there whole.
        let withRoute = picWithRoute ? early : nil
        picWithRoute = false

        let firstNumber = nextPictureNumber(), session = picSession
        let style = watchSettings.hdMapStyle
        let first = picFirst
        let small = firstGeometry(wide: wide)
        // The small one has the rider in the middle.
        let smallCenter = Self.moved(Self.moved(center, heading: pictureHeading, meters: (small.centerAhead - geometry.centerAhead) * geometry.metersPerPixel),
                                     heading: pictureHeading + 90, meters: side)
        picSendAt = nil
        picTask = Task { [weak self] in
            defer { self?.picTask = nil }
            var number = firstNumber
            let began = Date()
            var opening: WatchPictureRenderer.Output?
            if first {
                // Better the route alone than a black screen, if the streets do not come.
                opening = await WatchPictureRenderer.render(
                    center: smallCenter, headingDeg: pictureHeading, metersPerPixel: small.metersPerPixel,
                    width: small.width, height: small.height, style: style, route: road.ahead, passed: road.passed, wait: 2.5, partial: true)
            }
            guard let self, session == self.picSession, self.lastImgCoord != nil, self.activeWatchRouteId != nil else { return }
            // The watch may still be opening its map page. Its message can get lost, so this never waits long.
            let waitBegan = Date()
            while !self.picReady, Date() < self.picFallbackAt, Date().timeIntervalSince(waitBegan) < 6,
                  session == self.picSession, self.lastImgCoord != nil {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard session == self.picSession, self.lastImgCoord != nil else { return }
            self.picReady = true
            let late = Date().timeIntervalSince(began)
            if late > 3 {
                let waited = Date().timeIntervalSince(waitBegan)
                await self.watchLink.sendNote(String(format: "{\"t\":\"dbg\",\"m\":\"LATE draw %.1f wait %.1f\"}", late - waited, waited))
            }
            if let withRoute, withRoute.state != .drawing, withRoute.number > 0 {
                _ = await self.deliverPicture(withRoute.number, withRoute.messages, start: withRoute.start, session: session, isThere: true)
                guard session == self.picSession, self.lastImgCoord != nil else { return }
            }
            if let opening {
                let messages = WatchPicturePacker.messages(
                    id: number, stream: opening.stream, palette: opening.palette,
                    place: Self.picturePlace(opening, center: smallCenter, heading: pictureHeading, geometry: small, start: start,
                                             path: road.path(from: smallCenter)), fresh: fresh)
                let sent = await self.deliverPicture(number, messages, start: start, session: session)
                guard session == self.picSession, self.lastImgCoord != nil else { return }
                // Refused: the map page is not open yet. Try again soon.
                guard sent else {
                    await self.pictureFailed(number, start: start, session: session, why: "FIRST")
                    return
                }
                self.picFirst = false; self.watchMapLoading = false
                self.watchLink.diag("first picture P\(number) \(opening.byteCount) B in \(messages.count) messages, streets \(opening.complete)")
                number = self.nextPictureNumber()
            }
            let drawBegan = Date()
            let picture = await WatchPictureRenderer.render(
                center: center, headingDeg: pictureHeading, metersPerPixel: geometry.metersPerPixel,
                width: geometry.width, height: geometry.height, style: style, route: road.ahead, passed: road.passed, wait: 8)
            guard session == self.picSession, self.lastImgCoord != nil, self.activeWatchRouteId != nil else { return }
            guard let picture else {
                await self.pictureFailed(number, start: start, session: session, why: "no map data")
                return
            }
            let drawnMs = Int(Date().timeIntervalSince(drawBegan) * 1000)
            let messages = WatchPicturePacker.messages(
                id: number, stream: picture.stream, palette: picture.palette,
                place: Self.picturePlace(picture, center: center, heading: pictureHeading, geometry: geometry, start: start,
                                         path: road.path(from: center)), fresh: fresh && opening == nil)
            var job = (number: number, messages: messages, start: start, drawnMs: drawnMs)
            var jobSent = false
            var lastDone = Date()
            while true {
                // The next picture is drawn and sent while the watch unpacks this one, and waits there (the watch keeps one
                // waiting): it starts on it the moment this one is done. Until watch 1.0.71 it was sent only after the watch had
                // this one, so each picture waited for its own transfer and questions, and the map ran out at speed.
                let drawing = Task { await self.drawNextPicture(session: session) }
                if !jobSent {
                    guard await self.watchLink.sendPicture(job.messages, tag: "P\(job.number)") else {
                        drawing.cancel()
                        guard session == self.picSession, self.lastImgCoord != nil else { return }
                        if let n = await drawing.value { self.picPlan?.drop(start: n.start) }
                        await self.pictureFailed(job.number, start: job.start, session: session, why: "SEND")
                        return
                    }
                }
                let ahead = await drawing.value
                guard session == self.picSession, self.lastImgCoord != nil else { return }
                var aheadSent = false
                if let ahead { aheadSent = await self.watchLink.sendPicture(ahead.messages, tag: "P\(ahead.number)") }
                let confirmBegan = Date()
                let sent = await self.deliverPicture(job.number, job.messages, start: job.start, session: session, isThere: true)
                let confirmMs = Int(Date().timeIntervalSince(confirmBegan) * 1000)
                // A new route or setting came in meanwhile: this picture is no longer wanted.
                guard session == self.picSession, self.lastImgCoord != nil else { return }
                guard sent else {
                    if let ahead { self.picPlan?.drop(start: ahead.start) }
                    await self.pictureFailed(job.number, start: job.start, session: session, why: "SEND \(confirmMs)ms")
                    return
                }
                self.picFirst = false; self.watchMapLoading = false
                // From one picture done to the next: what the plan must look ahead by.
                let each = Date().timeIntervalSince(lastDone)
                lastDone = Date()
                self.picTransferS = min(15, 0.6 * self.picTransferS + 0.4 * max(Double(job.drawnMs) / 1000, each))
                self.watchLink.diag("picture P\(job.number) in \(job.messages.count) messages, drawn \(job.drawnMs) ms, done after "
                                    + String(format: "%.1f s", each) + (jobSent ? " (sent ahead)" : ""))
                guard let ahead else { return }
                job = ahead
                jobSent = aheadSent
            }
        }
    }

    /// Plans and draws the picture after the one on its way, from where the rider is now. Nil when none is needed yet.
    private func drawNextPicture(session: Int) async -> (number: Int, messages: [String], start: Double, drawnMs: Int)? {
        guard let traveled = picLastTraveled, let wRoute = watchRoute, picPlan != nil,
              // It reaches the watch after the one on its way: about two transfers from now.
              let p = picPlan?.next(traveled: traveled, speed: picLastSpeed, transferS: 2 * picTransferS) else { return nil }
        let m = WatchTileGrid.metersPerDegree, lonM = max(10_000.0, cos(wRoute.origin.latitude * .pi / 180) * m)
        let center = CLLocationCoordinate2D(latitude: wRoute.origin.latitude + p.center.y / m,
                                            longitude: wRoute.origin.longitude + p.center.x / lonM)
        let geometry = pictureGeometry(wide: picWide), road = pictureRoad(wRoute, plan: picPlan, picture: p)
        let began = Date()
        let picture = await WatchPictureRenderer.render(
            center: center, headingDeg: p.headingDeg, metersPerPixel: geometry.metersPerPixel,
            width: geometry.width, height: geometry.height, style: watchSettings.hdMapStyle,
            route: road.ahead, passed: road.passed, wait: 8)
        guard !Task.isCancelled, session == picSession, lastImgCoord != nil, let picture else {
            if session == picSession { picPlan?.drop(start: p.start) }
            return nil
        }
        let number = nextPictureNumber()
        let messages = WatchPicturePacker.messages(
            id: number, stream: picture.stream, palette: picture.palette,
            place: Self.picturePlace(picture, center: center, heading: p.headingDeg, geometry: geometry, start: p.start,
                                     path: road.path(from: center)), fresh: false)
        return (number: number, messages: messages, start: p.start, drawnMs: Int(Date().timeIntervalSince(began) * 1000))
    }

    private func pictureGeometry(wide: Bool) -> WatchPicturePlan.Geometry {
        let screen = WatchMapSnapshotter.screenSize(round: watchSettings.watchShape == .round)
        return WatchPicturePlan.Geometry(screenWidth: screen.w, screenHeight: screen.h,
                                         visibleHeightM: WatchMapSnapshotter.visibleHeightM(wide ? .medium : watchSettings.zoom))
    }

    private func firstGeometry(wide: Bool) -> WatchPicturePlan.Geometry {
        let screen = WatchMapSnapshotter.screenSize(round: watchSettings.watchShape == .round)
        return .first(screenWidth: screen.w, screenHeight: screen.h,
                      visibleHeightM: WatchMapSnapshotter.visibleHeightM(wide ? .medium : watchSettings.zoom))
    }

    private nonisolated static func picturePlace(_ p: WatchPictureRenderer.Output, center: CLLocationCoordinate2D, heading: Double,
                                                 geometry: WatchPicturePlan.Geometry, start: Double, path: [Int]) -> String {
        String(format: "\"z\":%d,\"c\":[%.6f,%.6f],\"h\":%d,\"q\":%d,\"w\":%d,\"x\":%d,\"s\":%d",
               WatchPictureRenderer.fullScale, center.latitude, center.longitude, Int(heading.rounded()) % 360,
               Int((geometry.metersPerPixel * 1000).rounded()), p.width, p.height, Int(start))
            + (path.isEmpty ? "" : ",\"r\":[" + path.map(String.init).joined(separator: ",") + "]")
    }

    private nonisolated static func moved(_ c: CLLocationCoordinate2D, heading: Double, meters: Double) -> CLLocationCoordinate2D {
        let rad = heading * .pi / 180, m = WatchTileGrid.metersPerDegree
        return CLLocationCoordinate2D(latitude: c.latitude + cos(rad) * meters / m,
                                      longitude: c.longitude + sin(rad) * meters / (cos(c.latitude * .pi / 180) * m))
    }

    /// The route as one picture shows it: grey up to where the picture takes over, then coloured.
    private struct PictureRoad {
        let passed: [CLLocationCoordinate2D]
        let ahead: [CLLocationCoordinate2D]
        var line: WatchPictureLine?
        var plan: WatchPicturePlan?
        var picture: WatchPicturePlan.Picture?
        var origin = CLLocationCoordinate2D()

        func path(from center: CLLocationCoordinate2D) -> [Int] {
            guard let line, let plan, let picture else { return [] }
            return line.path(for: picture, in: plan, center: NavModel.meters(center, from: origin))
        }
    }

    private nonisolated static func meters(_ c: CLLocationCoordinate2D, from o: CLLocationCoordinate2D) -> WatchPicturePlan.Point {
        let m = WatchTileGrid.metersPerDegree
        return .init(x: (c.longitude - o.longitude) * max(10_000.0, cos(o.latitude * .pi / 180) * m), y: (c.latitude - o.latitude) * m)
    }

    private nonisolated static func coordinate(_ p: WatchPicturePlan.Point, from o: CLLocationCoordinate2D) -> CLLocationCoordinate2D {
        let m = WatchTileGrid.metersPerDegree
        return CLLocationCoordinate2D(latitude: o.latitude + p.y / m,
                                      longitude: o.longitude + p.x / max(10_000.0, cos(o.latitude * .pi / 180) * m))
    }

    private func pictureRoad(_ wRoute: WatchRoute, plan: WatchPicturePlan?, picture: WatchPicturePlan.Picture) -> PictureRoad {
        let coords = route?.coordinates ?? [], origin = wRoute.origin
        guard let plan, let line = WatchPictureLine(points: coords.map { Self.meters($0, from: origin) }) else {
            return PictureRoad(passed: [], ahead: coords)
        }
        let at = line.locate(plan.point(at: picture.start), share: picture.start / plan.total)
        return PictureRoad(passed: line.slice(0, at).map { Self.coordinate($0.p, from: origin) },
                           ahead: line.slice(at, line.total).map { Self.coordinate($0.p, from: origin) },
                           line: line, plan: plan, picture: picture, origin: origin)
    }

    // MARK: The first picture, ready before the user taps Send

    @MainActor private final class EarlyPicture {
        enum State { case drawing, ready, sending, delivered, failed }
        let key: String
        /// Where on the route the rider is in this picture.
        let start: Double
        var state = State.drawing
        var number = 0
        var drawing: (output: WatchPictureRenderer.Output, place: String)?
        var messages: [String] = []
        init(key: String, start: Double) {
            self.key = key
            self.start = start
        }
    }

    /// A picture fits only the route and the settings it was drawn with.
    private var earlyKey: String {
        "\(routeVersion)|\(watchSettings.hdMapStyle.rawValue)|\(watchSettings.zoom.rawValue)|\(watchSettings.watchShape.rawValue)|\(watchSettings.wristOffsetDeg)"
    }

    /// Where along `plan` the rider is now; 0 when they are elsewhere.
    private func riderStart(_ plan: WatchPicturePlan, origin: CLLocationCoordinate2D) -> Double {
        guard let here = (lastLiveLocation ?? keepAlive.lastLocation)?.coordinate else { return 0 }
        let near = plan.nearest(to: Self.meters(here, from: origin))
        return near.distance < 60 ? near.s : 0
    }

    private func drawEarly(_ wRoute: WatchRoute) -> EarlyPicture? {
        let full = pictureGeometry(wide: false), small = firstGeometry(wide: false)
        guard let plan = Self.picturePlan(for: wRoute, geometry: full, tiltDeg: Double(watchSettings.wristOffsetDeg)) else { return nil }
        let start = riderStart(plan, origin: wRoute.origin), p = plan.picture(from: start)
        let e = EarlyPicture(key: earlyKey, start: start)
        let center = Self.moved(Self.moved(Self.coordinate(p.center, from: wRoute.origin), heading: p.headingDeg,
                                           meters: (small.centerAhead - full.centerAhead) * full.metersPerPixel),
                                heading: p.headingDeg + 90, meters: p.side)
        let road = pictureRoad(wRoute, plan: plan, picture: p), style = watchSettings.hdMapStyle
        Task {
            guard let output = await WatchPictureRenderer.render(
                center: center, headingDeg: p.headingDeg, metersPerPixel: small.metersPerPixel, width: small.width,
                height: small.height, style: style, route: road.ahead, passed: road.passed) else {
                e.state = .failed
                return
            }
            e.drawing = (output: output, place: Self.picturePlace(output, center: center, heading: p.headingDeg, geometry: small,
                                                                  start: start, path: road.path(from: center)))
            renumber(e)
            e.state = .ready
        }
        early = e
        return e
    }

    private func renumber(_ e: EarlyPicture) {
        guard let d = e.drawing else { return }
        e.number = nextPictureNumber()
        e.messages = WatchPicturePacker.messages(id: e.number, stream: d.output.stream, palette: d.output.palette, place: d.place, fresh: true)
    }

    /// Draws the first picture of a route that is shown on the iPhone and, when the watch's home page is open, sends it
    /// there. The route then follows in a moment and the watch's map page opens with a map.
    private func prepareEarlyPicture() {
        if early?.state == .sending { watchLink.clearPendingImageChunks() }
        earlyTask?.cancel()
        early = nil
        earlyTask = Task { [weak self] in
            // The rider may be looking through the routes.
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let self, !Task.isCancelled, let wRoute = self.watchRoute, let e = self.drawEarly(wRoute) else { return }
            var tries = 0
            let giveUp = Date().addingTimeInterval(180)
            while !Task.isCancelled, self.early === e, e.key == self.earlyKey, e.state != .failed, tries < 3, Date() < giveUp {
                if e.state == .ready, self.watchLink.canSendAhead, self.activeWatchRouteId == nil, !self.isSending,
                   ProStore.shared.hasProAccess {
                    tries += 1
                    e.state = .sending
                    let sent = await self.watchLink.sendPicture(e.messages, tag: "P\(e.number)", timeout: 12)
                    // `pictureWithRoute` took over meanwhile.
                    guard e.state == .sending, !Task.isCancelled else { return }
                    self.watchLink.diag("picture P\(e.number) ahead of the route: \(sent)")
                    if sent {
                        e.state = .delivered
                        return
                    }
                    self.renumber(e)
                    e.state = .ready
                }
                try? await Task.sleep(nanoseconds: tries > 0 ? 3_000_000_000 : 300_000_000)
            }
        }
    }

    /// What still has to go to the watch with the route so that its map page opens with a map, and the picture's number.
    /// Nil when the street data is not at hand within a moment: the route must not wait for it.
    private func pictureWithRoute(_ wRoute: WatchRoute) async -> (messages: [String], number: Int)? {
        guard watchSettings.bigPictureMode else { return nil }
        var usable = early
        if let old = usable {
            let now = Self.picturePlan(for: wRoute, geometry: pictureGeometry(wide: false)).map { riderStart($0, origin: wRoute.origin) } ?? 0
            // Drawn for another route, or the rider has ridden on.
            if old.key != earlyKey || old.state == .failed || abs(old.start - now) > 30 {
                if old.state == .sending { _ = await watchLink.takePictureQueue() }
                usable = nil
            }
        }
        guard let e = usable ?? drawEarly(wRoute) else { return nil }
        let deadline = Date().addingTimeInterval(1.5)
        while e.state == .drawing, Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        switch e.state {
        case .delivered:
            return (messages: [], number: e.number)
        case .sending:
            // Part of it is there already: only the rest goes along with the route.
            e.state = .ready
            if let rest = await watchLink.takePictureQueue() { return (messages: rest, number: e.number) }
            renumber(e)
            return (messages: e.messages, number: e.number)
        case .ready:
            return (messages: e.messages, number: e.number)
        case .drawing, .failed:
            early = nil
            return nil
        }
    }

    /// Goes up for ever, so the watch can tell a new picture from a late message of an old one.
    private func nextPictureNumber() -> Int {
        picNumber += 1
        UserDefaults.standard.set(picNumber, forKey: "watch.picNumber")
        return picNumber
    }

    /// Sends a picture and asks the watch about it until it has all of it: "delivered" only means that the message reached
    /// the watch, and some never got to the app there. Until 1.0.64 the iPhone took silence for a yes after 3 s, and the
    /// watch's request for the missing messages came later than that.
    /// - Parameter isThere: it was sent before; only ask and repeat what is missing.
    private func deliverPicture(_ number: Int, _ messages: [String], start: Double, session: Int, isThere: Bool = false) async -> Bool {
        func wanted() -> Bool { lastImgCoord != nil && session == picSession && !Task.isCancelled }
        picSendAt = Date()
        picReport = nil
        picInWork = number
        defer { picInWork = 0 }
        picRecent.append((id: number, messages: messages, start: start))
        if picRecent.count > 5 { picRecent.removeFirst() }
        var note = ""
        if !isThere {
            guard await watchLink.sendPicture(messages, tag: "P\(number)") else { return false }
            note = watchLink.sentNote
        }
        var silent = 0, again = 0, lost = 0
        // 1.0.66 needed up to 26 s to unpack a picture; 1.0.67 about half that.
        let giveUp = Date().addingTimeInterval(40)
        while wanted(), Date() < giveUp {
            picReport = nil
            let text = "{\"t\":\"ask\",\"id\":\(number)" + (note.isEmpty ? "" : ",\"m\":\"\(note)\"") + "}"
            note = ""
            _ = await watchLink.ask(text) { [weak self] in self?.picReport?.id == number }
            guard wanted() else { return false }
            guard let report = picReport, report.id == number else {
                silent += 1
                // No word at all. Every message was confirmed, so go on; `pictureReport` still hears a late answer.
                if silent >= 6 { return true }
                try? await Task.sleep(nanoseconds: 400_000_000)
                continue
            }
            silent = 0
            if report.state == 1 {
                watchLink.pictureArrived(lost: lost)
                if lost > 0 { watchLink.diag("picture P\(number): \(lost) messages sent again") }
                return true
            }
            if report.state == -1 {
                again += 1
                lost += messages.count
                guard again < 3, await watchLink.sendPicture(messages, tag: "P\(number)") else { return false }
            } else if report.missing.isEmpty {
                // Still unpacking.
                try? await Task.sleep(nanoseconds: 400_000_000)
            } else {
                let list = Self.pieces(report.missing, of: messages)
                lost += list.count
                guard !list.isEmpty, await watchLink.sendPicture(list, tag: "P\(number)+") else { return false }
            }
            note = watchLink.sentNote
        }
        return false
    }

    /// Piece 0 is the second message; -1 asks for the first one.
    private nonisolated static func pieces(_ list: [Int], of messages: [String]) -> [String] {
        list.filter { $0 >= -1 && $0 + 1 < messages.count }.map { messages[$0 + 1] }
    }

    private func pictureReport(_ id: Int, state: Int, missing: [Int]) {
        picReport = (id: id, state: state, missing: missing)
        // `deliverPicture` waits for it. Anything else is about a picture it is done with.
        guard id != picInWork, state != 1 else { return }
        if state == 0 {
            let messages = picRecent.last { $0.id == id }?.messages ?? (early?.number == id ? early?.messages : nil) ?? []
            let again = Self.pieces(missing, of: messages)
            if !again.isEmpty { Task { await watchLink.repeatMessages(again) } }
        } else if let lost = picRecent.last(where: { $0.id == id }), lost.start >= 0 {
            picPlan?.drop(start: lost.start)
        }
    }

    /// Plans the same picture again after a short pause and tells the watch's log why.
    private func pictureFailed(_ number: Int, start: Double, session: Int, why: String) async {
        if session == picSession {
            picPlan?.drop(start: start)
            picOff = nil
            picRetryAt = Date().addingTimeInterval(1)
        }
        watchLink.diag("picture P\(number) failed: \(why)")
        await watchLink.sendNote("{\"t\":\"dbg\",\"m\":\"P\(number) \(why)\"}")
    }

    private static func picturePlan(for wRoute: WatchRoute, geometry: WatchPicturePlan.Geometry, tiltDeg: Double = 0) -> WatchPicturePlan? {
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
        return WatchPicturePlan(line: line, cum: cum, geometry: geometry, tiltDeg: tiltDeg)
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
                var results: [RouteResult]
                if isReroute {
                    results = [try await routeWithRetry(from: start, to: destination, mode: mode,
                                                        heading: heading, attempts: 4)]
                } else {
                    results = try await routing.routes(from: start, to: destination, mode: mode)
                }
                if Task.isCancelled { return }
                results = results.map { Self.joined($0, from: start) }
                setAlternatives(results)
                if !isReroute { offerOfflineMap(near: start, mode: mode) }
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
        // The big pictures bring their own streets, so neither the route nor a tap on Send has to wait for these.
        let pictures = watchSettings.bigPictureMode || watchSettings.textOnly
        if pictures {
            mapPending = false
            if !isReroute, watchSettings.bigPictureMode { prepareEarlyPicture() }
        }
        if pictures, isReroute {
            features = lastFeatures
            let version = routeVersion
            Task {
                // Speed limits for the new route.
                guard let found = await featuresQuickly(along: result.coordinates, seconds: 20), !found.roads.isEmpty,
                      version == routeVersion else { return }
                lastFeatures = found
                if let full = pack(found) { watchRoute = full }
            }
        } else if isReroute {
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
        if isReroute, !pictures, pendingRerouteClassification, let newRoute = watchRoute {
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
        } else if !isReroute || pictures {
            // The new route starts at the rider, and the watch's map page shows it at once.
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
                return try await quickRouting.route(from: start, to: end, mode: mode, heading: heading)
            } catch is URLError where attempt < attempts {
                attempt += 1
                try await Task.sleep(nanoseconds: 1_000_000_000)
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
        if watchSettings.bigPictureMode {
            watchMapLoading = true
            // Never left spinning: after 90 s the watch has a picture or says why not.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 90_000_000_000)
                if self?.routeCounter == routeId { self?.watchMapLoading = false }
            }
        }
        // Settings go first so the watch applies the theme and zoom before drawing the route;
        // slimMessages sends a tiny initial payload (~5-8 packets, <1.5 s) so long routes never OOM
        // the watch, and {"t":"done"} triggers immediate start while live `pos`+`vp` stream ahead.
        let messages = [watchSettings.message] + WatchPacker.slimMessages(for: watchRoute, routeId: routeId, roadDetail: watchSettings.roadDetail.rawValue,
                                                                                  lineOnly: watchSettings.bigPictureMode || watchSettings.textOnly) + ["{\"t\":\"done\",\"id\":\(routeId)}"]
        let bytes = messages.reduce(0) { $0 + $1.utf8.count }
        func count(_ kind: String) -> Int { messages.filter { $0.hasPrefix("{\"t\":\"" + kind + "\"") }.count }
        watchLink.diag("packets total \(messages.count) roads \(count("roads")) water \(count("water")) names \(count("names"))")
        isSending = true
        // The watch is on its map page: it can take a new route there.
        let pageOpen = (watchSettings.bigPictureMode && picReady || watchSettings.textOnly) && watchNavigating && activeWatchRouteId != nil
        // The watch opens its map page again for this route and says when it is ready.
        picReady = false
        picWithRoute = false
        picRecent = []
        picFallbackAt = .distantFuture
        // Cancel any in-flight HD map snapshot or queued BLE image chunks BEFORE sending the new route/reroute.
        // The rest of a first picture on its way goes along with the route (`pictureWithRoute`).
        if early?.state != .sending { watchLink.clearPendingImageChunks() }
        lastImgCoord = nil
        lastImgSentAt = .distantPast
        let useWatch = watchLink.canUse
        // The watch acks right after "end", often while map detail is still being sent.
        awaitingAck = routeId
        Task {
            do {
                if useWatch, pageOpen, await sendToOpenPage(watchRoute, routeId: routeId) {
                    sendStatus = L("Đồng hồ đã nhận tuyến mới.", "The watch has the new route.")
                } else if useWatch {
                    // The first map picture goes right before the closing "done".
                    let picture = await pictureWithRoute(watchRoute)
                    // "done" says which picture belongs to this route.
                    let done = picture.map { "{\"t\":\"done\",\"id\":\(routeId),\"p\":\($0.number)}" } ?? messages[messages.count - 1]
                    let report = try await watchLink.send(Array(messages.dropLast()) + (picture?.messages ?? []) + [done])
                    picWithRoute = picture != nil && report.extrasFailed == 0
                    if report.sent > 0 { watchSettings.markSynced() }
                    if report.routeDelivered {
                        activeWatchRouteId = routeId
                        if !picReady { picFallbackAt = Date().addingTimeInterval(2.5) }
                        lastViewportCenter = nil
                        lastImgCoord = nil
                        lastImgSentAt = .distantPast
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

    /// A new route while the watch shows its big picture page (wrong turn). Going through the watch's home page, as for a
    /// first route, took seconds. Returns false when the watch does not answer: an older watch app, or the page is gone.
    private func sendToOpenPage(_ wRoute: WatchRoute, routeId: Int) async -> Bool {
        var messages = WatchPacker.openPageMessages(for: wRoute, routeId: routeId)
        if watchSettings.needsSync { messages.insert(watchSettings.message, at: 0) }
        guard let report = try? await watchLink.send(messages), report.sent == messages.count else { return false }
        let deadline = Date().addingTimeInterval(3)
        while lastAckedId != routeId, Date() < deadline { try? await Task.sleep(nanoseconds: 30_000_000) }
        guard lastAckedId == routeId else {
            watchLink.diag("route \(routeId): no answer from the open map page")
            picReady = false
            return false
        }
        watchSettings.markSynced()
        activeWatchRouteId = routeId
        picReady = true
        lastImgCoord = nil
        // Runs once this send is over.
        Task { [weak self] in
            guard let self, let loc = self.lastLiveLocation ?? self.keepAlive.lastLocation else { return }
            self.streamWatchLocation(loc, force: true)
        }
        return true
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

    /// Offers the offline map of the rider's region once, for motorbike routes: it routes motorbikes fastest and
    /// without a connection.
    private func offerOfflineMap(near start: CLLocationCoordinate2D, mode: TravelMode) {
        guard mode == .moto, !ValhallaRouter.shared.isAvailable,
              let region = OfflineMapManager.RegionID.allCases.first(where: { $0.contains(start) }),
              !OfflineMapManager.isInstalledOnDisk(region) else { return }
        let key = "offline.offered.\(region.rawValue)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        offerOfflineRegion = region
    }

    /// When the router began the route away from the rider (on a road it does not know or may not use), the route
    /// starts at the rider: a straight piece to where the router began it. The phone, the watch and the off-route check
    /// then agree that the rider is on the route.
    static func joined(_ r: RouteResult, from start: CLLocationCoordinate2D) -> RouteResult {
        guard let first = r.coordinates.first else { return r }
        let gap = CLLocation(latitude: start.latitude, longitude: start.longitude)
            .distance(from: CLLocation(latitude: first.latitude, longitude: first.longitude))
        guard gap > 25, gap < 300 else { return r }
        var out = r
        out.coordinates.insert(start, at: 0)
        out.distance += gap
        out.duration += gap / 4
        if !out.turns.isEmpty { out.turns[0].distance += gap }
        return out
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
