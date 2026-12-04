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
    }

    enum RoadDetail: Int, CaseIterable, Identifiable {
        case light = 0, medium = 1, full = 2
        var id: Int { rawValue }
        var label: String {
            switch self {
            case .light: return L("Nhẹ (Fit 3/4)", "Light")
            case .medium: return L("Vừa", "Medium")
            case .full: return L("Đầy đủ (GT)", "Full")
            }
        }
    }

    @Published var showClock: Bool { didSet { save() } }
    /// Centre of the time pill on each face shape, as fractions of the screen (dragged in Settings).
    /// The watch picks the one for its own shape.
    @Published var clockRect: CGPoint { didSet { save() } }
    @Published var clockRound: CGPoint { didSet { save() } }
    @Published var faceShape: FaceShape { didSet { defaults.set(faceShape.rawValue, forKey: "watch.faceShape") } }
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
        faceShape = FaceShape(rawValue: defaults.string(forKey: "watch.faceShape") ?? "") ?? .rectangle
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
        wristOffsetDeg = max(-90, min(90, defaults.integer(forKey: "watch.wo")))
        needsSync = defaults.bool(forKey: "watch.needsSync")
    }

    private func save() {
        defaults.set(showClock, forKey: "watch.showClock")
        defaults.set([Double(clockRect.x), Double(clockRect.y)], forKey: "watch.clockRect")
        defaults.set([Double(clockRound.x), Double(clockRound.y)], forKey: "watch.clockRound")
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

    /// {"t":"cfg","as":1,"vb":1,"ks":1,"zm":0,"th":"dark","lg":"vi","ck":1,"cr":[775,46],"cc":[700,200]};
    /// see docs/watch-protocol.md. `cr` / `cc`: clock centre on rectangular / round faces, in ‰ of width and height.
    var message: String {
        func permille(_ p: CGPoint) -> String { "[\(Int((p.x * 1000).rounded())),\(Int((p.y * 1000).rounded()))]" }
        return "{\"t\":\"cfg\",\"as\":\(autoStart ? 1 : 0),\"vb\":\(vibrate ? 1 : 0),\"ks\":\(keepScreenOn ? 1 : 0),\"zm\":\(zoom.rawValue),\"th\":\"\(theme.rawValue)\",\"lg\":\"\(L10n.code)\",\"ck\":\(showClock ? 1 : 0),\"cr\":\(permille(clockRect)),\"cc\":\(permille(clockRound)),\"wo\":\(wristOffsetDeg),\"m\":\(mapMode)}"
    }

    private static func point(_ array: [Any]?) -> CGPoint? {
        guard let values = array as? [Double], values.count == 2 else { return nil }
        return CGPoint(x: values[0], y: values[1])
    }
}
