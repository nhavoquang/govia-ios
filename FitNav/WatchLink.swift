import Foundation

/// Sends route messages to the watch.
/// The real implementation will use Huawei Wear Engine (P2P messages to com.nhavo.fitnav).
/// Until the Wear Engine SDK is added, `PreviewWatchLink` only records what would be sent.
protocol WatchLink {
    var isRealDevice: Bool { get }
    func send(_ messages: [String]) async throws
}

final class PreviewWatchLink: WatchLink {
    private(set) var lastSent: [String] = []
    var isRealDevice: Bool { false }

    func send(_ messages: [String]) async throws {
        lastSent = messages
        #if DEBUG
        for message in messages {
            print("[watch]", message)
        }
        #endif
    }
}
