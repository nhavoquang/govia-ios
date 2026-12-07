import ActivityKit
import Foundation

/// Manages the iOS Lock Screen & Dynamic Island Live Activity during active navigation.
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()

    private var activity: Activity<GoViaNavAttributes>?
    private var lastState: GoViaNavAttributes.ContentState?
    private var lastUpdateAt: Date = .distantPast

    private init() {}

    func sync(destination: String,
              direction: String,
              distanceMeters: Double,
              streetName: String,
              remainingMeters: Double,
              remainingSeconds: Double,
              speedLimit: Int) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let eta = Date().addingTimeInterval(max(60, remainingSeconds))
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm"
        let etaStr = fmt.string(from: eta)

        let state = GoViaNavAttributes.ContentState(
            direction: direction,
            distanceToTurn: NavModel.distanceText(distanceMeters),
            streetName: streetName.isEmpty ? destination : streetName,
            etaText: etaStr,
            remainingText: "\(NavModel.durationText(remainingSeconds)) · \(NavModel.distanceText(remainingMeters))",
            speedLimit: speedLimit
        )

        if let current = activity {
            let now = Date()
            if state == lastState { return }
            if state.direction == lastState?.direction && now.timeIntervalSince(lastUpdateAt) < 2.0 {
                return
            }
            lastState = state
            lastUpdateAt = now
            Task {
                await current.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(300)))
            }
        } else {
            let attrs = GoViaNavAttributes(destination: destination.isEmpty ? "GoVia" : destination)
            do {
                let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))
                activity = try Activity.request(attributes: attrs, content: content, pushType: nil)
                lastState = state
                lastUpdateAt = Date()
            } catch {
                // Live Activity unavailable or declined; fail silently without disrupting navigation.
            }
        }
    }

    func end() {
        guard let current = activity else { return }
        activity = nil
        lastState = nil
        Task {
            await current.end(nil, dismissalPolicy: .immediate)
        }
    }
}
