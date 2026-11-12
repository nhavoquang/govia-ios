import CoreLocation
import XCTest
@testable import GoVia

/// Drives GuidanceTracker along a synthetic L-shaped route and checks what would be announced.
final class GuidanceTests: XCTestCase {

    override func setUp() {
        super.setUp()
        L10n.vietnamese = true   // assertions below use the Vietnamese texts
    }

    private let origin = CLLocationCoordinate2D(latitude: 21.0245, longitude: 105.8412)

    /// x, y in metres east/north of `origin`.
    private func coord(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: origin.latitude + y / 111_320,
                               longitude: origin.longitude + x / (111_320 * cos(origin.latitude * .pi / 180)))
    }

    /// 1000 m east, turn left, 500 m north, arrive. Points every 10 m.
    private func route() -> RouteResult {
        var pts: [CLLocationCoordinate2D] = []
        for i in 0...100 { pts.append(coord(Double(i) * 10, 0)) }
        for i in 1...50 { pts.append(coord(1000, Double(i) * 10)) }
        let turns = [
            RouteTurn(direction: "left", distance: 1000, street: "Trần Phú", location: coord(1000, 0)),
            RouteTurn(direction: "arrive", distance: 500, street: "Hồ Gươm", location: coord(1000, 500)),
        ]
        return RouteResult(coordinates: pts, distance: 1500, duration: 300, turns: turns)
    }

    private func drive(_ tracker: inout GuidanceTracker, _ points: [CLLocationCoordinate2D]) -> [GuidanceTracker.Event] {
        points.flatMap { tracker.update($0, accuracy: 8) }
    }

    func testAnnouncesTurnOnceAtEachDistanceThenArrives() {
        var tracker = GuidanceTracker(route: route())
        XCTAssertEqual(tracker.turnAlong[0], 1000, accuracy: 1)
        XCTAssertEqual(tracker.totalMeters, 1500, accuracy: 1)

        // Drive east in 5 m steps with 3 m sideways jitter.
        let east = stride(from: 0.0, through: 1000, by: 5).map { coord($0, ($0.truncatingRemainder(dividingBy: 20) < 10) ? 3 : -3) }
        let north = stride(from: 5.0, through: 500, by: 5).map { coord(1000 + 2, $0) }
        let events = drive(&tracker, east + north)

        XCTAssertEqual(events.first, .approaching(turn: 0, meters: 300))
        XCTAssertEqual(events.filter { if case .approaching(0, _) = $0 { return true }; return false }.count, 1)
        XCTAssertEqual(events.filter { $0 == .turnNow(turn: 0) }.count, 1)
        XCTAssertFalse(events.contains(.offRoute))
        XCTAssertEqual(events.last, .arrived)
        XCTAssertTrue(events.contains { if case .approaching(1, _) = $0 { return true }; return false })

        // Nothing more after arriving.
        XCTAssertEqual(tracker.update(coord(1000, 500)), [])
    }

    func testOffRouteNeedsSeveralFixesAndIsReportedOnce() {
        var tracker = GuidanceTracker(route: route())
        _ = drive(&tracker, [coord(0, 0), coord(100, 0), coord(200, 0)])
        // One bad fix is ignored.
        XCTAssertEqual(tracker.update(coord(250, 120)), [])
        XCTAssertEqual(tracker.update(coord(260, 0)), [])
        // Three in a row far from the route: one offRoute.
        let off = drive(&tracker, (0..<6).map { coord(300 + Double($0) * 10, 150) })
        XCTAssertEqual(off, [.offRoute])
    }

    func testInaccurateFixesAreIgnored() {
        var tracker = GuidanceTracker(route: route())
        XCTAssertEqual(tracker.update(coord(800, 0), accuracy: 120), [])
        XCTAssertEqual(tracker.progress, 0)
    }

    func testNotificationText() {
        let tracker = GuidanceTracker(route: route())
        let far = tracker.text(for: .approaching(turn: 0, meters: 300), destinationName: "Hồ Gươm")
        XCTAssertEqual(far.title, "Sau 300 m: rẽ trái")
        XCTAssertEqual(far.body, "vào Trần Phú")
        XCTAssertEqual(tracker.text(for: .turnNow(turn: 0), destinationName: "").title, "Rẽ trái ngay")
        XCTAssertEqual(tracker.text(for: .arrived, destinationName: "Hồ Gươm").body, "Hồ Gươm")
        L10n.vietnamese = false
        XCTAssertEqual(tracker.text(for: .approaching(turn: 0, meters: 300), destinationName: "").title, "In 300 m: turn left")
        XCTAssertEqual(tracker.text(for: .turnNow(turn: 0), destinationName: "").title, "Turn left now")
        L10n.vietnamese = true
    }
}
