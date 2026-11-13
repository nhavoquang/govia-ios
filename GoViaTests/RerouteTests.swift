import CoreLocation
import XCTest
@testable import GoVia

/// Off-route handling on the phone: which reroute requests start a new route, the OSRM query
/// that keeps the rider's heading, and the saved trip that survives an app restart.
final class RerouteTests: XCTestCase {
    func testStaleRouteIdIsIgnored() {
        var gate = RerouteGate()
        XCTAssertFalse(gate.shouldStart(routeId: 3, currentId: 4, busy: false, now: Date()))
        XCTAssertTrue(gate.shouldStart(routeId: 4, currentId: 4, busy: false, now: Date()))
    }

    func testRepeatedRequestsWhileBusyAreIgnoredThenAllowed() {
        var gate = RerouteGate()
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(gate.shouldStart(routeId: 1, currentId: 1, busy: false, now: t0))
        // Watch and phone both report the same detour while the route is still being computed.
        XCTAssertFalse(gate.shouldStart(routeId: 1, currentId: 1, busy: true, now: t0.addingTimeInterval(5)))
        // Stuck for longer than busyInterval: try again.
        XCTAssertTrue(gate.shouldStart(routeId: 1, currentId: 1, busy: true, now: t0.addingTimeInterval(25)))
        // Not busy any more (previous reroute done): a new detour is answered at once.
        XCTAssertTrue(gate.shouldStart(routeId: 1, currentId: 1, busy: false, now: t0.addingTimeInterval(26)))
    }

    func testRouteURLKeepsHeading() throws {
        let base = URL(string: "https://routing.openstreetmap.de")!
        let start = CLLocationCoordinate2D(latitude: 21.03, longitude: 105.85)
        let end = CLLocationCoordinate2D(latitude: 21.02, longitude: 105.84)
        let withHeading = try XCTUnwrap(RoutingService.url(base: base, from: start, to: end, mode: .moto, heading: -90.4))
        XCTAssertTrue(withHeading.absoluteString.contains("bearings=270,60;&radiuses=40;unlimited"), withHeading.absoluteString)
        let plain = try XCTUnwrap(RoutingService.url(base: base, from: start, to: end, mode: .moto, heading: nil))
        XCTAssertFalse(plain.absoluteString.contains("bearings"))
    }

    func testActiveTripSurvivesRestartButExpires() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "RerouteTests"))
        defaults.removePersistentDomain(forName: "RerouteTests")
        let now = Date(timeIntervalSince1970: 50_000)
        ActiveTrip.save(destination: CLLocationCoordinate2D(latitude: 21.0, longitude: 105.8),
                        name: "Hồ Gươm", mode: .car, defaults: defaults, now: now)
        let trip = try XCTUnwrap(ActiveTrip.load(defaults: defaults, now: now.addingTimeInterval(600)))
        XCTAssertEqual(trip.name, "Hồ Gươm")
        XCTAssertEqual(trip.mode, .car)
        XCTAssertEqual(trip.destination.latitude, 21.0, accuracy: 1e-9)
        XCTAssertNil(ActiveTrip.load(defaults: defaults, now: now.addingTimeInterval(ActiveTrip.maxAge + 1)))
        ActiveTrip.clear(defaults: defaults)
        XCTAssertNil(ActiveTrip.load(defaults: defaults, now: now))
    }
}
