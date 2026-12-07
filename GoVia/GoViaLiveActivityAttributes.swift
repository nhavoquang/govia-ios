import ActivityKit
import Foundation

/// Shared ActivityAttributes between GoVia app and GoViaLiveActivity widget extension.
struct GoViaNavAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var direction: String
        var distanceToTurn: String
        var streetName: String
        var etaText: String
        var remainingText: String
        var speedLimit: Int
    }

    var destination: String
}
