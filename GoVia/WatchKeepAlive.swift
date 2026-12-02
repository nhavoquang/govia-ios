import CoreLocation
import Foundation

/// Keeps GoVia running on the iPhone while the watch navigates.
///
/// iOS suspends an app soon after it goes to the background. A suspended app cannot answer the
/// watch's "reroute" request, so the rider would be left without a new route. Background GPS
/// (blue indicator in the status bar) keeps the app alive; its fixes also give the phone's own
/// position and heading as a fallback. It stops when the watch says "arrived" or "ended", when
/// the route is cleared, or after `maxDuration` as a safety net for a lost "ended" message.
@MainActor
final class WatchKeepAlive: NSObject {
    private let manager = CLLocationManager()
    private(set) var isActive = false
    private(set) var lastLocation: CLLocation?
    /// Called on every valid GPS fix while active so `NavModel` can stream position & local map slices to the watch.
    var onLocation: ((CLLocation) -> Void)?
    private var stopTask: Task<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 4
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
    }

    /// `expectedSeconds` is the route's duration; the keep-alive ends at most 2× that + 30 min later.
    func start(expectedSeconds: Double) {
        let status = manager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return }
        if !isActive {
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
            manager.startUpdatingLocation()
            isActive = true
        }
        let maxDuration = min(6 * 3600, max(1800, expectedSeconds * 2 + 1800))
        stopTask?.cancel()
        stopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(maxDuration * 1_000_000_000))
            if Task.isCancelled { return }
            self?.stop()
        }
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        guard isActive else { return }
        isActive = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }
}

extension WatchKeepAlive: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in
            self.lastLocation = last
            self.onLocation?(last)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
