import CoreGraphics
import Foundation

/// Watch app settings, edited on the iPhone and sent to the watch as {"t":"cfg",...}.
/// The watch stores them, so they also apply when it navigates without the phone.
@MainActor
final class WatchSettings: ObservableObject {
    enum Zoom: Int, CaseIterable, Identifiable {
        case near = 0, medium = 1, far = 2
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .near: return L("Gần", "Near")
            case .medium: return L("Vừa", "Medium")
            case .far: return L("Xa", "Far")
            }
        }
    }

    enum MapTheme: String, CaseIterable, Identifiable {
        case dark, light
        var id: String { rawValue }
        var label: String { self == .dark ? L("Tối", "Dark") : L("Sáng", "Light") }
    }

    /// Shape used only to draw the preview on the phone.
    enum FaceShape: String, CaseIterable, Identifiable {
        case rectangle, round
        var id: String { rawValue }
        var label: String { self == .rectangle ? L("Mặt vuông", "Square face") : L("Mặt tròn", "Round face") }

        /// The shape of a Huawei watch by the name it has in Huawei Health ("HUAWEI WATCH GT 5-1A2"); nil for names not known.
        static func of(watchNamed name: String) -> FaceShape? {
            func has(_ pattern: String) -> Bool { name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
            if has("\\b(fit|band|watch d[0-9]?)\\b|\\bfit ?[0-9]") { return .rectangle }
            if has("\\bgt\\b|\\bgt ?[0-9]|\\bultimate\\b|\\bwatch [3-9]\\b") { return .round }
            return nil
        }
    }

    enum RoadDetail: Int, CaseIterable, Identifiable {
        case light = 0, medium = 1, full = 2
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .light: return L("Thấp", "Low")
            case .medium: return L("Vừa", "Medium")
            case .full: return L("Cao", "High")
            }
        }
    }

    enum WatchViewMode: Int, CaseIterable, Identifiable {
        case vector2D = 0
        case cockpit25D = 1
        // 2 was a map of small picture tiles; on the watch it is now the page without a map (`modeOnWatch`).
        case bigPicture = 3
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .vector2D: return L("2D Vector", "2D Vector")
            case .cockpit25D: return "2.5D"
            case .bigPicture: return "2D HD"
            }
        }
    }

    /// Map visual styles for 2D HD mode on the watch (inspired by GNavi style picker).
    enum HDMapStyle: String, CaseIterable, Identifiable {
        case darkSimple
        case darkModern
        case lightModern
        case lightSimple
        case satellite

        var id: String { rawValue }

        var label: String {
            switch self {
            case .darkSimple: return L("Tối đơn giản", "Simple Dark")
            case .darkModern: return L("Hiện đại tối", "Modern Dark")
            case .lightModern: return L("Hiện đại sáng", "Modern Light")
            case .lightSimple: return L("Sáng đơn giản", "Simple Light")
            case .satellite: return L("Vệ tinh", "Satellite")
            }
        }

        var isLight: Bool {
            self == .lightModern || self == .lightSimple
        }
    }

    @Published var showClock: Bool { didSet { save() } }
    /// Centre of the time pill on each face shape, as fractions of the screen (dragged in Settings).
    /// The watch picks the one for its own shape.
    @Published var clockRect: CGPoint { didSet { save() } }
    @Published var clockRound: CGPoint { didSet { save() } }
    /// Left-corridor HUD positions (fractions of screen, x in 0..0.32) for rect & round faces:
    /// trip (4-stat box), sl (speed limit), ext1 & ext2 (spare future badges).
    @Published var hudTripRect: CGPoint { didSet { save() } }
    @Published var hudSlRect: CGPoint { didSet { save() } }
    @Published var hudExt1Rect: CGPoint { didSet { save() } }
    @Published var hudExt2Rect: CGPoint { didSet { save() } }
    @Published var hudTripRound: CGPoint { didSet { save() } }
    @Published var hudSlRound: CGPoint { didSet { save() } }
    @Published var hudExt1Round: CGPoint { didSet { save() } }
    @Published var hudExt2Round: CGPoint { didSet { save() } }
    @Published var faceShape: FaceShape { didSet { defaults.set(faceShape.rawValue, forKey: "watch.faceShape"); needsSync = true; defaults.set(true, forKey: "watch.needsSync") } }
    /// Shape of the watch that is (or was last) connected, nil when its name does not tell. `faceShape` is only what the
    /// layout editors show; what the watch gets follows `watchShape`.
    @Published private(set) var connectedShape: FaceShape?
    var watchShape: FaceShape { connectedShape ?? faceShape }

    func watchFound(named name: String) {
        let shape = FaceShape.of(watchNamed: name)
        guard shape != connectedShape else { return }
        connectedShape = shape
        defaults.set(shape?.rawValue, forKey: "watch.connectedShape")
        if let shape { faceShape = shape }
        needsSync = true
        defaults.set(true, forKey: "watch.needsSync")
    }

    @Published var autoStart: Bool { didSet { save() } }
    @Published var vibrate: Bool { didSet { save() } }
    @Published var keepScreenOn: Bool { didSet { save() } }
    @Published var zoom: Zoom { didSet { save() } }
    @Published var theme: MapTheme { didSet { save() } }
    /// Performance / map detail controls offloaded to iPhone so Fit 3/4 stay fast and crash-free.
    @Published var showStreetNames: Bool { didSet { save() } }
    @Published var showSpeedLimit: Bool { didSet { save() } }
    @Published var roadDetail: RoadDetail { didSet { save() } }
    /// High-detail GT-only options (OFF by default; ignored on Fit 3/4 Light/Medium).
    @Published var showBlocks: Bool { didSet { save() } }
    @Published var showAlerts: Bool { didSet { save() } }
    @Published var showZoomCtrl: Bool { didSet { save() } }
    /// Dual-Mode: 0 = Live Stream `vp` (default), 1 = Offline City Tiles + Auto-Fallback.
    @Published var mapMode: Int { didSet { save() } }
    /// Watch navigation display mode: 0 = 2D Vector Canvas, 1 = 2.5D Cockpit (default), 3 = 2D HD, map pictures drawn by the iPhone.
    @Published var watchViewMode: WatchViewMode { didSet { save() } }
    @Published var hdMapStyle: HDMapStyle { didSet { save() } }
    /// Temporary: 2D vector frame interval on the watch (index into `vecDtTable`; 0 = automatic).
    @Published var vecDt: Int { didSet { save() } }
    static let vecDtTable = [0, 100, 150, 200, 280, 400]
    var gameMode25D: Bool { watchViewMode == .cockpit25D }
    /// The vector map does not work on round watches (GT) yet: they show the next turn as text and a sign.
    var textOnly: Bool { watchViewMode == .vector2D && watchShape == .round }
    /// Name of a mode as the connected watch shows it.
    func label(of mode: WatchViewMode) -> String { mode == .vector2D && watchShape == .round ? "Text" : mode.label }
    /// Which of its pages the watch opens.
    var modeOnWatch: Int { textOnly ? 2 : watchViewMode.rawValue }
    /// One picture larger than the screen, sent as a file.
    var bigPictureMode: Bool { watchViewMode == .bigPicture }
    /// Wrist Angle Offset in degrees [-90, +90] for comfortable riding angle.
    @Published var wristOffsetDeg: Int {
        didSet {
            let clamped = max(-90, min(90, wristOffsetDeg))
            if wristOffsetDeg != clamped { wristOffsetDeg = clamped; return }
            save()
        }
    }
    /// Set when a value changed since it was last sent to the watch.
    @Published private(set) var needsSync = false

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        showClock = defaults.object(forKey: "watch.showClock") as? Bool ?? false
        clockRect = Self.point(defaults.array(forKey: "watch.clockRect")) ?? ClockZone.defaultPoint(.rectangle)
        clockRound = Self.point(defaults.array(forKey: "watch.clockRound")) ?? ClockZone.defaultPoint(.round)
        hudTripRect = Self.point(defaults.array(forKey: "watch.hud.trip.rect")) ?? CGPoint(x: 0.16, y: 0.42)
        hudSlRect = Self.point(defaults.array(forKey: "watch.hud.sl.rect")) ?? CGPoint(x: 0.17, y: 0.75)
        hudExt1Rect = Self.point(defaults.array(forKey: "watch.hud.cam.rect")) ?? CGPoint(x: 0.85, y: 0.22)
        hudExt2Rect = Self.point(defaults.array(forKey: "watch.hud.sig.rect")) ?? CGPoint(x: 0.85, y: 0.40)
        hudTripRound = Self.point(defaults.array(forKey: "watch.hud.trip.round")) ?? CGPoint(x: 0.20, y: 0.42)
        hudSlRound = Self.point(defaults.array(forKey: "watch.hud.sl.round")) ?? CGPoint(x: 0.22, y: 0.72)
        hudExt1Round = Self.point(defaults.array(forKey: "watch.hud.cam.round")) ?? CGPoint(x: 0.80, y: 0.28)
        hudExt2Round = Self.point(defaults.array(forKey: "watch.hud.sig.round")) ?? CGPoint(x: 0.80, y: 0.46)
        faceShape = FaceShape(rawValue: defaults.string(forKey: "watch.faceShape") ?? "") ?? .rectangle
        connectedShape = FaceShape(rawValue: defaults.string(forKey: "watch.connectedShape") ?? "")
        autoStart = defaults.object(forKey: "watch.autoStart") as? Bool ?? true
        vibrate = defaults.object(forKey: "watch.vibrate") as? Bool ?? true
        keepScreenOn = defaults.object(forKey: "watch.keepScreenOn") as? Bool ?? true
        zoom = Zoom(rawValue: defaults.integer(forKey: "watch.zoom")) ?? .near
        theme = MapTheme(rawValue: defaults.string(forKey: "watch.theme") ?? "") ?? .dark
        showStreetNames = defaults.object(forKey: "watch.sn") as? Bool ?? false
        showSpeedLimit = defaults.object(forKey: "watch.sp") as? Bool ?? false
        roadDetail = RoadDetail(rawValue: defaults.object(forKey: "watch.rd") as? Int ?? 0) ?? .light
        showBlocks = defaults.object(forKey: "watch.blk") as? Bool ?? false
        showAlerts = defaults.object(forKey: "watch.al") as? Bool ?? false
        showZoomCtrl = defaults.object(forKey: "watch.zc") as? Bool ?? false
        mapMode = defaults.integer(forKey: "watch.mapMode")
        if let rawMode = defaults.object(forKey: "watch.viewMode") as? Int,
           let parsed = WatchViewMode(rawValue: rawMode) {
            watchViewMode = parsed
        } else if defaults.object(forKey: "watch.viewMode") as? Int == 2 {
            watchViewMode = .bigPicture
        } else if let legacy25 = defaults.object(forKey: "watch.g25") as? Bool {
            watchViewMode = legacy25 ? .cockpit25D : .cockpit25D
        } else {
            watchViewMode = .cockpit25D
        }
        hdMapStyle = HDMapStyle(rawValue: defaults.string(forKey: "watch.hdStyle") ?? "") ?? .darkSimple
        vecDt = defaults.integer(forKey: "watch.vecDt")
        wristOffsetDeg = max(-90, min(90, defaults.integer(forKey: "watch.wo")))
        needsSync = defaults.bool(forKey: "watch.needsSync")
    }

    private func save() {
        defaults.set(showClock, forKey: "watch.showClock")
        defaults.set([Double(clockRect.x), Double(clockRect.y)], forKey: "watch.clockRect")
        defaults.set([Double(clockRound.x), Double(clockRound.y)], forKey: "watch.clockRound")
        defaults.set([Double(hudTripRect.x), Double(hudTripRect.y)], forKey: "watch.hud.trip.rect")
        defaults.set([Double(hudSlRect.x), Double(hudSlRect.y)], forKey: "watch.hud.sl.rect")
        defaults.set([Double(hudExt1Rect.x), Double(hudExt1Rect.y)], forKey: "watch.hud.cam.rect")
        defaults.set([Double(hudExt2Rect.x), Double(hudExt2Rect.y)], forKey: "watch.hud.sig.rect")
        defaults.set([Double(hudTripRound.x), Double(hudTripRound.y)], forKey: "watch.hud.trip.round")
        defaults.set([Double(hudSlRound.x), Double(hudSlRound.y)], forKey: "watch.hud.sl.round")
        defaults.set([Double(hudExt1Round.x), Double(hudExt1Round.y)], forKey: "watch.hud.cam.round")
        defaults.set([Double(hudExt2Round.x), Double(hudExt2Round.y)], forKey: "watch.hud.sig.round")
        defaults.set(autoStart, forKey: "watch.autoStart")
        defaults.set(vibrate, forKey: "watch.vibrate")
        defaults.set(keepScreenOn, forKey: "watch.keepScreenOn")
        defaults.set(zoom.rawValue, forKey: "watch.zoom")
        defaults.set(theme.rawValue, forKey: "watch.theme")
        defaults.set(showStreetNames, forKey: "watch.sn")
        defaults.set(showSpeedLimit, forKey: "watch.sp")
        defaults.set(roadDetail.rawValue, forKey: "watch.rd")
        defaults.set(showBlocks, forKey: "watch.blk")
        defaults.set(showAlerts, forKey: "watch.al")
        defaults.set(showZoomCtrl, forKey: "watch.zc")
        defaults.set(mapMode, forKey: "watch.mapMode")
        defaults.set(watchViewMode.rawValue, forKey: "watch.viewMode")
        defaults.set(watchViewMode == .cockpit25D, forKey: "watch.g25")
        defaults.set(hdMapStyle.rawValue, forKey: "watch.hdStyle")
        defaults.set(vecDt, forKey: "watch.vecDt")
        defaults.set(wristOffsetDeg, forKey: "watch.wo")
        needsSync = true
        defaults.set(true, forKey: "watch.needsSync")
    }

    /// The app language changed: the watch gets it with the next route.
    func languageChanged() {
        needsSync = true
        defaults.set(true, forKey: "watch.needsSync")
    }

    func markSynced() {
        needsSync = false
        defaults.set(false, forKey: "watch.needsSync")
    }

    func resetHudDefaults() {
        clockRect = ClockZone.defaultPoint(.rectangle)
        clockRound = ClockZone.defaultPoint(.round)
        hudTripRect = CGPoint(x: 0.16, y: 0.42)
        hudSlRect = CGPoint(x: 0.17, y: 0.75)
        hudExt1Rect = CGPoint(x: 0.85, y: 0.22)
        hudExt2Rect = CGPoint(x: 0.85, y: 0.40)
        hudTripRound = CGPoint(x: 0.20, y: 0.42)
        hudSlRound = CGPoint(x: 0.22, y: 0.72)
        hudExt1Round = CGPoint(x: 0.80, y: 0.28)
        hudExt2Round = CGPoint(x: 0.80, y: 0.46)
    }

    /// Dynamic quality parameters driven from iOS -> Watch so Fit 3/4 stay light while GT/future watches run richer.
    /// Minimum time between two map redraws on the watch; 0 = the watch picks it from its own draw time.
    var dynamicFrameIntervalMs: Int {
        Self.vecDtTable[min(max(vecDt, 0), Self.vecDtTable.count - 1)]
    }
    var dynamicSmoothRadiusM: Int { roadDetail == .full ? 240 : 160 }
    var dynamicMaxLabels: Int { roadDetail == .full ? 6 : 3 }

    /// {"t":"cfg",...}; includes dynamic quality params (`dt`, `smR`, `ml`, `sb`, `sa`, `sz`) and `hud` permille layout.
    var message: String {
        func permille(_ p: CGPoint) -> String { "[\(Int((p.x * 1000).rounded())),\(Int((p.y * 1000).rounded()))]" }
        func pm(_ v: CGFloat) -> Int { max(0, min(1000, Int((v * 1000).rounded()))) }
        let trip = watchShape == .round ? hudTripRound : hudTripRect
        let sl = watchShape == .round ? hudSlRound : hudSlRect
        let e1 = watchShape == .round ? hudExt1Round : hudExt1Rect
        let e2 = watchShape == .round ? hudExt2Round : hudExt2Rect
        let hud = "[\(pm(trip.x)),\(pm(trip.y)),\(pm(sl.x)),\(pm(sl.y)),\(pm(e1.x)),\(pm(e1.y)),\(pm(e2.x)),\(pm(e2.y))]"
        let isGT = roadDetail == .full
        // The same settings as the watch stores them (persist.js): its map page has no room for code that builds this.
        func pair(_ p: CGPoint) -> String { "\(Int((p.x * 1000).rounded()));\(Int((p.y * 1000).rounded()))" }
        let stored = [autoStartFields, "\(showClock ? 1 : 0);\(pair(clockRect));\(pair(clockRound))", "0", "\(wristOffsetDeg)",
                      hud.dropFirst().dropLast().replacingOccurrences(of: ",", with: ";"), "\(modeOnWatch)"].joined(separator: ",")
        return "{\"t\":\"cfg\",\"as\":\(autoStart ? 1 : 0),\"vb\":\(vibrate ? 1 : 0),\"ks\":\(keepScreenOn ? 1 : 0),\"zm\":\(zoom.rawValue),\"th\":\"\(theme.rawValue)\",\"lg\":\"\(L10n.code)\",\"ck\":\(showClock ? 1 : 0),\"cr\":\(permille(clockRect)),\"cc\":\(permille(clockRound)),\"wo\":\(wristOffsetDeg),\"m\":\(mapMode),\"g25\":\(modeOnWatch),\"dt\":\(dynamicFrameIntervalMs),\"smR\":\(dynamicSmoothRadiusM),\"ml\":\(dynamicMaxLabels),\"sb\":\(isGT && showBlocks ? 1 : 0),\"sa\":\(isGT && showAlerts ? 1 : 0),\"sz\":\(isGT && showZoomCtrl ? 1 : 0),\"hud\":\(hud),\"sv\":\"\(stored)\"}"
    }

    private var autoStartFields: String {
        [vibrate ? "1" : "0", keepScreenOn ? "1" : "0", "\(zoom.rawValue)", L10n.code, autoStart ? "1" : "0",
         theme.rawValue == "light" ? "1" : "0"].joined(separator: ",")
    }

    private static func point(_ array: [Any]?) -> CGPoint? {
        guard let values = array as? [Double], values.count == 2 else { return nil }
        return CGPoint(x: values[0], y: values[1])
    }
}
