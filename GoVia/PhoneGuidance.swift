import CoreLocation
import Foundation
import UserNotifications

/// Turn-by-turn on the phone, announced as notifications.
///
/// Huawei Health already mirrors iPhone notifications to any paired Huawei watch (Fit, GT, Band…),
/// which then vibrates and shows the text. So this works without the GoVia watch app and without
/// Wear Engine: a fallback that every user with an iPhone and a Huawei watch can use.

/// Pure progress logic, kept free of CoreLocation managers and notifications so it can be unit tested.
struct GuidanceTracker {
    enum Event: Equatable {
        /// `meters` before turn `turn` (rounded to 10 m).
        case approaching(turn: Int, meters: Int)
        /// The turn is right ahead.
        case turnNow(turn: Int)
        case offRoute
        case arrived
    }

    let route: RouteResult
    var farMeters: Double = 300
    var nearMeters: Double = 60
    /// Distance from the route that counts as off route, after `offRouteFixes` fixes in a row.
    var offRouteMeters: Double = 50
    var offRouteFixes = 3

    /// Distance along the route of each coordinate, and of each turn.
    private(set) var along: [Double] = []
    private(set) var turnAlong: [Double] = []
    /// Metres travelled along the route so far.
    private(set) var progress: Double = 0
    private(set) var nextTurn: Int?

    private var segment = 0
    private var announcedFar = Set<Int>()
    private var announcedNear = Set<Int>()
    private var offCount = 0
    private var offReported = false
    private var arrivedReported = false

    init(route: RouteResult) {
        self.route = route
        var total = 0.0
        along = route.coordinates.indices.map { i in
            if i > 0 { total += Self.meters(route.coordinates[i - 1], route.coordinates[i]) }
            return total
        }
        // Each turn sits at the closest route point, searching forward so turns stay in order.
        var from = 0
        let count = route.coordinates.count
        turnAlong = route.turns.map { turn in
            guard count > 0 else { return 0 }
            var best = from
            var bestDistance = Double.greatestFiniteMagnitude
            for i in from..<count {
                let d = Self.meters(route.coordinates[i], turn.location)
                if d < bestDistance { bestDistance = d; best = i }
            }
            from = best
            return along[best]
        }
        nextTurn = route.turns.isEmpty ? nil : 0
    }

    var totalMeters: Double { along.last ?? 0 }
    var remainingMeters: Double { max(0, totalMeters - progress) }

    /// Metres to the next turn, if any.
    var metersToNextTurn: Double? {
        guard let nextTurn else { return nil }
        return max(0, turnAlong[nextTurn] - progress)
    }

    /// Feeds one GPS fix; returns what should be announced.
    mutating func update(_ position: CLLocationCoordinate2D, accuracy: Double = 10) -> [Event] {
        guard route.coordinates.count >= 2, accuracy <= 50, !arrivedReported else { return [] }
        var events: [Event] = []

        // Project onto the route near where we were (look a little back, further ahead).
        let lo = max(0, segment - 5)
        let hi = min(route.coordinates.count - 2, segment + 300)
        var bestDistance = Double.greatestFiniteMagnitude
        var bestAlong = progress
        var bestSegment = segment
        for i in lo...hi {
            let (d, t) = Self.project(position, route.coordinates[i], route.coordinates[i + 1])
            if d < bestDistance {
                bestDistance = d
                bestSegment = i
                bestAlong = along[i] + t * (along[i + 1] - along[i])
            }
        }

        if bestDistance > offRouteMeters {
            offCount += 1
            if offCount >= offRouteFixes && !offReported {
                offReported = true
                events.append(.offRoute)
            }
            return events
        }
        offCount = 0
        offReported = false
        segment = bestSegment
        // GPS jitter must not move us backwards much.
        if bestAlong > progress - 30 { progress = max(progress, bestAlong) }

        // Next turn = first one still ahead.
        nextTurn = turnAlong.indices.first { turnAlong[$0] > progress + 5 }

        if remainingMeters <= 30 {
            arrivedReported = true
            events.append(.arrived)
            return events
        }
        guard let turn = nextTurn else { return events }
        let distance = turnAlong[turn] - progress
        if route.turns[turn].direction == "arrive" {
            // "Arriving" is announced once, at the far distance; arrival itself comes above.
            if distance <= farMeters && !announcedFar.contains(turn) {
                announcedFar.insert(turn)
                events.append(.approaching(turn: turn, meters: Self.round10(distance)))
            }
            return events
        }
        if distance <= nearMeters {
            if !announcedNear.contains(turn) {
                announcedNear.insert(turn)
                announcedFar.insert(turn)
                events.append(.turnNow(turn: turn))
            }
        } else if distance <= farMeters && !announcedFar.contains(turn) {
            announcedFar.insert(turn)
            events.append(.approaching(turn: turn, meters: Self.round10(distance)))
        }
        return events
    }

    // MARK: Text

    static func action(_ direction: String) -> String {
        switch direction {
        case "left": return L("rẽ trái", "turn left")
        case "right": return L("rẽ phải", "turn right")
        case "sharp_left": return L("rẽ gắt trái", "sharp left")
        case "sharp_right": return L("rẽ gắt phải", "sharp right")
        case "uturn": return L("quay đầu", "make a U-turn")
        case "arrive": return L("tới nơi", "arrive")
        default: return L("đi thẳng", "go straight")
        }
    }

    /// Title and body of the notification for an event.
    func text(for event: Event, destinationName: String) -> (title: String, body: String) {
        func street(_ turn: Int) -> String {
            let name = route.turns[turn].street
            return name.isEmpty ? "" : L("vào \(name)", "onto \(name)")
        }
        switch event {
        case .approaching(let turn, let meters):
            let action = Self.action(route.turns[turn].direction)
            if route.turns[turn].direction == "arrive" {
                return (L("Sau \(meters) m: \(action)", "In \(meters) m: \(action)"), destinationName)
            }
            return (L("Sau \(meters) m: \(action)", "In \(meters) m: \(action)"), street(turn))
        case .turnNow(let turn):
            let action = Self.action(route.turns[turn].direction)
            return (Self.capitalized(action) + L(" ngay", " now"), street(turn))
        case .offRoute:
            return (L("Lệch đường", "Off route"), L("Đang tìm đường mới...", "Finding a new route..."))
        case .arrived:
            return (L("Đã đến nơi", "Arrived"), destinationName)
        }
    }

    // MARK: Geometry (local flat-earth metres; fine at city scale)

    static func meters(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let k = 111_320.0
        let dx = (b.longitude - a.longitude) * k * cos(a.latitude * .pi / 180)
        let dy = (b.latitude - a.latitude) * k
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Distance from `p` to segment a–b, and how far along it (0…1) the closest point is.
    static func project(_ p: CLLocationCoordinate2D, _ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> (Double, Double) {
        let k = 111_320.0
        let c = cos(a.latitude * .pi / 180)
        let bx = (b.longitude - a.longitude) * k * c, by = (b.latitude - a.latitude) * k
        let px = (p.longitude - a.longitude) * k * c, py = (p.latitude - a.latitude) * k
        let len2 = bx * bx + by * by
        let t = len2 > 0 ? max(0, min(1, (px * bx + py * by) / len2)) : 0
        let dx = px - t * bx, dy = py - t * by
        return ((dx * dx + dy * dy).squareRoot(), t)
    }

    static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return String(first).uppercased() + String(text.dropFirst())
    }

    static func round10(_ meters: Double) -> Int { max(10, Int((meters / 10).rounded()) * 10) }
}

/// Runs `GuidanceTracker` on live GPS (also with the screen locked) and posts the notifications.
@MainActor
final class PhoneGuidance: NSObject, ObservableObject {
    @Published private(set) var isActive = false
    /// One line for the app, e.g. "Rẽ phải sau 250 m · Trần Phú".
    @Published private(set) var statusLine = ""
    @Published private(set) var notificationsDenied = false

    /// Called when the rider left the route; the owner computes a new route and calls `replace`.
    var onReroute: ((CLLocation) -> Void)?
    /// True while the GoVia watch app navigates: it already vibrates for each turn, and Huawei Health
    /// would mirror these notifications to the watch too (double buzz, pop-ups over the map).
    var suppressNotifications = false

    private let manager = CLLocationManager()
    private var tracker: GuidanceTracker?
    private var destinationName = ""
    private var lastNotificationId: String?
    private var counter = 0

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = 5
        manager.pausesLocationUpdatesAutomatically = false
        UNUserNotificationCenter.current().delegate = self
    }

    func start(route: RouteResult, destinationName: String) {
        self.destinationName = destinationName
        tracker = GuidanceTracker(route: route)
        isActive = true
        statusLine = L("Đang bắt GPS...", "Getting GPS...")
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in self.notificationsDenied = !granted }
        }
        manager.requestWhenInUseAuthorization()
        // Keeps GPS running with the screen locked (blue indicator in the status bar).
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        post(title: L("Bắt đầu chỉ đường", "Navigation started"), body: destinationName)
    }

    /// New route after a reroute; keeps guiding.
    func replace(route: RouteResult) {
        guard isActive else { return }
        tracker = GuidanceTracker(route: route)
        statusLine = L("Đã có đường mới", "New route ready")
        post(title: L("Đã có đường mới", "New route ready"), body: destinationName)
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        tracker = nil
        statusLine = ""
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        if let id = lastNotificationId {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [id])
        }
    }

    private func handle(_ location: CLLocation) {
        guard isActive, var tracker else { return }
        let events = tracker.update(location.coordinate, accuracy: location.horizontalAccuracy)
        self.tracker = tracker
        for event in events {
            let text = tracker.text(for: event, destinationName: destinationName)
            if !suppressNotifications { post(title: text.title, body: text.body) }
            if event == .offRoute { onReroute?(location) }
            if event == .arrived {
                statusLine = L("Đã đến nơi", "Arrived")
                isActive = false
                manager.stopUpdatingLocation()
                manager.allowsBackgroundLocationUpdates = false
                return
            }
        }
        if let meters = tracker.metersToNextTurn, let turn = tracker.nextTurn {
            let t = tracker.route.turns[turn]
            let action = GuidanceTracker.action(t.direction)
            let street = t.street.isEmpty ? "" : " · \(t.street)"
            statusLine = GuidanceTracker.capitalized(action) + L(" sau ", " in ") + NavModel.distanceText(meters) + street
        }
    }

    /// One notification at a time: the previous one is removed so the watch shows only the latest.
    private func post(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        if let id = lastNotificationId {
            center.removeDeliveredNotifications(withIdentifiers: [id])
        }
        counter += 1
        let id = "govia.guidance.\(counter)"
        lastNotificationId = id
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = "govia.guidance"
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}

extension PhoneGuidance: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.handle(last) }
    }
}

extension PhoneGuidance: UNUserNotificationCenterDelegate {
    /// Show the banner (and so pass it on to the watch) even while GoVia is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
