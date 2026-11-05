import Foundation

/// Sends route messages to the watch.
/// `HuaweiWatchLink` uses Huawei Wear Engine (P2P messages to com.nhavo.govia).
/// Builds without Wear Engine credentials use `PreviewWatchLink`, which only records what would be sent.
protocol WatchLink {
    var isRealDevice: Bool { get }
    @discardableResult
    func send(_ messages: [String]) async throws -> WatchSendReport
}

final class PreviewWatchLink: WatchLink {
    private(set) var lastSent: [String] = []
    var isRealDevice: Bool { false }

    @discardableResult
    func send(_ messages: [String]) async throws -> WatchSendReport {
        lastSent = messages
        #if DEBUG
        for message in messages {
            print("[watch]", message)
        }
        #endif
        return WatchSendReport(sent: messages.count, total: messages.count, routeDelivered: true, extrasFailed: 0)
    }
}
