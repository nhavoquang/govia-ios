import CoreLocation
import XCTest
@testable import GoVia

/// Several routes to choose from on the phone: the OSRM query asks for alternatives and every
/// route in the answer is kept, fastest first.
final class RouteChoiceTests: XCTestCase {
    private func route(_ seconds: Double, _ metres: Double, street: String) -> String {
        """
        {"distance":\(metres),"duration":\(seconds),
         "geometry":{"coordinates":[[105.85,21.03],[105.851,21.031],[105.852,21.031]]},
         "legs":[{"steps":[
           {"distance":150,"name":"Hàng Bài","maneuver":{"type":"depart","location":[105.85,21.03]}},
           {"distance":100,"name":"\(street)","maneuver":{"type":"turn","modifier":"left","location":[105.851,21.031]}},
           {"distance":0,"name":"\(street)","maneuver":{"type":"arrive","location":[105.852,21.031]}}]}]}
        """
    }

    func testAllRoutesAreKeptFastestFirst() throws {
        let json = #"{"code":"Ok","routes":["# + [route(600, 4200, street: "Tràng Tiền"),
                                               route(660, 3900, street: "Lý Thái Tổ"),
                                               route(720, 4600, street: "Hai Bà Trưng"),
                                               route(800, 5000, street: "Bà Triệu")].joined(separator: ",") + "]}"
        let routes = try RoutingService.parseAll(Data(json.utf8))
        XCTAssertEqual(routes.count, RoutingService.maxAlternatives)
        XCTAssertEqual(routes.map(\.duration), [600, 660, 720])
        XCTAssertEqual(routes[1].turns.first?.street, "Lý Thái Tổ")
        XCTAssertEqual(routes[1].turns.first?.direction, "left")
        // parse() is still the first (fastest) route.
        XCTAssertEqual(try RoutingService.parse(Data(json.utf8)).duration, 600)
    }

    func testOneRouteIsStillAValidChoice() throws {
        let json = #"{"code":"Ok","routes":["# + route(600, 4200, street: "Tràng Tiền") + "]}"
        XCTAssertEqual(try RoutingService.parseAll(Data(json.utf8)).count, 1)
        XCTAssertThrowsError(try RoutingService.parseAll(Data(#"{"code":"Ok","routes":[]}"#.utf8)))
    }

    func testQueryAsksForAlternativesOnlyForANewTrip() throws {
        let base = URL(string: "https://routing.openstreetmap.de")!
        let a = CLLocationCoordinate2D(latitude: 21.03, longitude: 105.85)
        let b = CLLocationCoordinate2D(latitude: 21.02, longitude: 105.84)
        let trip = try XCTUnwrap(RoutingService.url(base: base, from: a, to: b, mode: .moto, heading: nil, alternatives: true))
        XCTAssertTrue(trip.absoluteString.contains("alternatives=3"), trip.absoluteString)
        let reroute = try XCTUnwrap(RoutingService.url(base: base, from: a, to: b, mode: .moto, heading: 90))
        XCTAssertFalse(reroute.absoluteString.contains("alternatives"))
    }

    // MARK: Apple Maps suggestions followed on OpenStreetMap roads

    func testViaPointsAreNotRealStops() throws {
        // Two legs: Hàng Bài -> (via) -> left onto Tràng Tiền -> arrive.
        let json = """
        {"code":"Ok","routes":[{"distance":900,"duration":120,
         "geometry":{"coordinates":[[105.85,21.03],[105.851,21.031],[105.852,21.031]]},
         "legs":[
          {"steps":[
           {"distance":300,"name":"Hàng Bài","maneuver":{"type":"depart","location":[105.85,21.03]}},
           {"distance":0,"name":"Hàng Bài","maneuver":{"type":"arrive","location":[105.8505,21.0305]}}]},
          {"steps":[
           {"distance":200,"name":"Hàng Bài","maneuver":{"type":"depart","location":[105.8505,21.0305]}},
           {"distance":400,"name":"Tràng Tiền","maneuver":{"type":"turn","modifier":"left","location":[105.851,21.031]}},
           {"distance":0,"name":"Tràng Tiền","maneuver":{"type":"arrive","location":[105.852,21.031]}}]}]}]}
        """
        let route = try RoutingService.parse(Data(json.utf8))
        XCTAssertEqual(route.turns.map(\.direction), ["left", "arrive"])
        XCTAssertEqual(route.turns[0].distance, 500, accuracy: 0.1)   // 300 + 200 across the via point
        XCTAssertEqual(route.turns[1].distance, 400, accuracy: 0.1)
    }

    func testViaURLKeepsDirectionAtEachPoint() throws {
        let base = URL(string: "https://routing.openstreetmap.de")!
        let a = CLLocationCoordinate2D(latitude: 21.03, longitude: 105.85)
        let b = CLLocationCoordinate2D(latitude: 21.02, longitude: 105.84)
        let via = [(CLLocationCoordinate2D(latitude: 21.025, longitude: 105.845), -10.0)]
        let url = try XCTUnwrap(RoutingService.viaURL(base: base, from: a, to: b, via: via, mode: .car)).absoluteString
        XCTAssertTrue(url.contains("105.850000,21.030000;105.845000,21.025000;105.840000,21.020000"), url)
        XCTAssertTrue(url.contains("bearings=;350,45;&radiuses=unlimited;30;unlimited"), url)
        XCTAssertTrue(url.contains("continue_straight=true"), url)
    }

    /// An L-shaped path: 2 km east, then 2 km north.
    private func lPath() -> [CLLocationCoordinate2D] {
        var line: [CLLocationCoordinate2D] = []
        let lat0 = 21.0, lon0 = 105.8
        let dLon = 1 / (111_320 * cos(lat0 * .pi / 180)), dLat = 1 / 111_320.0
        for m in stride(from: 0.0, through: 2000, by: 50) { line.append(.init(latitude: lat0, longitude: lon0 + m * dLon)) }
        for m in stride(from: 50.0, through: 2000, by: 50) { line.append(.init(latitude: lat0 + m * dLat, longitude: lon0 + 2000 * dLon)) }
        return line
    }

    func testViaPointsStayOffTheBend() {
        let path = lPath()
        let vias = AppleRoutePlanner.viaPoints(path)
        XCTAssertEqual(vias.count, 3)   // 4 km -> one every ~1.2 km
        let corner = CLLocation(latitude: path[40].latitude, longitude: path[40].longitude)
        for (point, heading) in vias {
            XCTAssertGreaterThan(CLLocation(latitude: point.latitude, longitude: point.longitude).distance(from: corner), 39)
            // East on the first leg, north on the second.
            XCTAssertTrue(AppleRoutePlanner.angleDifference(heading, 90) < 5 || AppleRoutePlanner.angleDifference(heading, 0) < 5, "\(heading)")
        }
        XCTAssertTrue(AppleRoutePlanner.viaPoints(Array(path.prefix(5))).isEmpty)   // 200 m: too short
    }

    func testSameWayIsNotOfferedTwiceAndChoiceIsKept() {
        let path = lPath()
        let shifted = path.map { CLLocationCoordinate2D(latitude: $0.latitude + 0.00005, longitude: $0.longitude) }  // ~5 m
        XCTAssertTrue(AppleRoutePlanner.isSame(path, shifted))
        let straight = [path[0], path[path.count - 1]]   // the diagonal: another way
        XCTAssertFalse(AppleRoutePlanner.isSame(path, straight))

        func r(_ c: [CLLocationCoordinate2D], _ s: RouteSource = .osm) -> RouteResult {
            RouteResult(coordinates: c, distance: 4000, duration: 600, turns: [], source: s)
        }
        let a = r(path), b = r(straight), c = r(Array(path.prefix(41)) + [path[path.count - 1]])
        // List full: the Apple route replaces OSRM's last alternative, unless the rider chose it.
        let apple = r(path.reversed().map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude - 0.01) }, .apple)
        let merged = AppleRoutePlanner.merge([a, b, c], adding: [apple], selectedId: a.id)
        XCTAssertEqual(merged.map(\.id), [a.id, b.id, apple.id])
        let kept = AppleRoutePlanner.merge([a, b, c], adding: [apple], selectedId: c.id)
        XCTAssertEqual(kept.map(\.id), [a.id, apple.id, c.id])
        // A duplicate of a shown route is ignored.
        XCTAssertEqual(AppleRoutePlanner.merge([a], adding: [r(shifted, .apple)], selectedId: nil).count, 1)
    }
}
