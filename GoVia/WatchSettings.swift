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

    @Published var autoStart: Bool { didSet { save() } }
    @Published var vibrate: Bool { didSet { save() } }
    @Published var keepScreenOn: Bool { didSet { save() } }
    @Published var zoom: Zoom { didSet { save() } }
    @Published var theme: MapTheme { didSet { save() } }
    /// Set when a value changed since it was last sent to the watch.
    @Published private(set) var needsSync = false

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        autoStart = defaults.object(forKey: "watch.autoStart") as? Bool ?? true
        vibrate = defaults.object(forKey: "watch.vibrate") as? Bool ?? true
        keepScreenOn = defaults.object(forKey: "watch.keepScreenOn") as? Bool ?? true
        zoom = Zoom(rawValue: defaults.integer(forKey: "watch.zoom")) ?? .near
        theme = MapTheme(rawValue: defaults.string(forKey: "watch.theme") ?? "") ?? .dark
        needsSync = defaults.bool(forKey: "watch.needsSync")
    }

    private func save() {
        defaults.set(autoStart, forKey: "watch.autoStart")
        defaults.set(vibrate, forKey: "watch.vibrate")
        defaults.set(keepScreenOn, forKey: "watch.keepScreenOn")
        defaults.set(zoom.rawValue, forKey: "watch.zoom")
        defaults.set(theme.rawValue, forKey: "watch.theme")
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

    /// {"t":"cfg","as":1,"vb":1,"ks":1,"zm":0,"th":"dark","lg":"vi"}; see docs/watch-protocol.md.
    var message: String {
        "{\"t\":\"cfg\",\"as\":\(autoStart ? 1 : 0),\"vb\":\(vibrate ? 1 : 0),\"ks\":\(keepScreenOn ? 1 : 0),\"zm\":\(zoom.rawValue),\"th\":\"\(theme.rawValue)\",\"lg\":\"\(L10n.code)\"}"
    }
}
