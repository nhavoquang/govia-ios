import CoreLocation
import XCTest
@testable import GoVia

/// Checks the exact messages the iPhone sends to the watch (docs/watch-protocol.md).
/// Every message is also printed as "GOVIA_MSG <json>" so CI can hand them to the watch's own decoder.
final class WatchProtocolTests: XCTestCase {

    override func setUp() {
        super.setUp()
        L10n.vietnamese = true   // assertions below use the Vietnamese texts
    }


    // MARK: Decoder (mirror of the watch's decoder)

    private static let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_")

    private func decodeInts(_ z: String) throws -> [Int] {
        var out: [Int] = []
        var value = 0, shift = 1
        for ch in z {
            guard let i = Self.alphabet.firstIndex(of: ch) else { throw NSError(domain: "bad char \(ch)", code: 1) }
            if i >= 32 {
                value += (i - 32) * shift
                shift *= 32
            } else {
                value += i * shift
                out.append(value % 2 == 0 ? value / 2 : -(value + 1) / 2)
                value = 0
                shift = 1
            }
        }
        XCTAssertEqual(shift, 1, "unterminated varint")
        return out
    }

    // MARK: Fixtures

    private let origin = CLLocationCoordinate2D(latitude: 21.0245, longitude: 105.8412)

    private func coord(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: origin.latitude + y / 110_540,
                               longitude: origin.longitude + x / (cos(origin.latitude * .pi / 180) * 111_320))
    }

    /// A long zig-zag route (forces several route messages) with turns.
    private func fixtureRoute() -> RouteResult {
        var pts: [CLLocationCoordinate2D] = []
        for i in 0..<400 {
            let x = Double(i) * 23.0
            let y = (i % 2 == 0 ? 0.0 : 35.0) + Double(i / 50) * 120
            pts.append(coord(x, y))
        }
        var turns: [RouteTurn] = []
        for k in stride(from: 40, to: 400, by: 40) {
            turns.append(RouteTurn(direction: k % 80 == 0 ? "left" : "right", distance: 900,
                                   street: "Phố \"Hàng\" Trống \\ \(k)", location: pts[k]))
        }
        turns.append(RouteTurn(direction: "arrive", distance: 120, street: "Hồ Hoàn Kiếm", location: pts.last!))
        return RouteResult(coordinates: pts, distance: 9_800, duration: 1_500, turns: turns)
    }

    private func fixtureFeatures() -> MapFeatures {
        var f = MapFeatures()
        for i in 0..<60 {
            let y = Double(i % 10) * 40 - 100
            f.roads.append(RoadLine(cls: i % 4, name: i % 3 == 0 ? "Đường Trần Hưng Đạo \(i)" : (i % 3 == 1 ? "Kiệt 152 Lý Tự Trọng" : nil),
                                    points: (0..<25).map { coord(Double(i) * 150 + Double($0) * 30, y + Double($0 % 3) * 8) }))
        }
        // Roads lying on the route with speed limits: 50 km/h for the first 2 km, 60 km/h after.
        func routePoint(_ i: Int) -> CLLocationCoordinate2D {
            let zig: Double = i % 2 == 0 ? 0 : 35
            let step: Double = Double(i / 50) * 120
            return coord(Double(i) * 23, zig + step)
        }
        f.roads.append(RoadLine(cls: 3, name: nil, points: (0..<88).map(routePoint), maxspeed: 50))
        f.roads.append(RoadLine(cls: 3, name: nil, points: (87..<150).map(routePoint), maxspeed: 60))
        f.green.append(WaterArea(points: (0..<40).map { k in
            let a = Double(k) / 40 * 2 * .pi
            return coord(600 + 120 * cos(a), -200 + 80 * sin(a))
        }))
        for k in 0..<30 {
            f.places.append(MapPlace(kind: k % 2 == 0 ? "a" : "h", name: "Phường \"Hàng\" Bạc \(k)", location: coord(Double(k) * 300, 150)))
        }
        f.places.append(MapPlace(kind: "a", name: "Quá xa", location: coord(0, 5000)))
        f.water.append(WaterArea(points: (0..<200).map { k in
            let a = Double(k) / 200 * 2 * .pi
            return coord(2000 + 300 * cos(a), 300 + 180 * sin(a))
        }))
        return f
    }

    // MARK: Tests

    func testEncodingExamplesFromSpec() {
        XCTAssertEqual([0, 1, -1, 15, -16, 16, 1000, -43].map(WatchPacker.encodeInt),
                       ["0", "2", "1", "U", "V", "W1", "m-1", "r2"])
        XCTAssertEqual(WatchPacker.encodeRoute([[-2, 0], [-3, -43], [-72, -40]]),
                       ["{\"t\":\"route\",\"k\":0,\"z\":\"301r2f46\"}"])
    }

    func testFullMessageSetRoundTrips() throws {
        var packed = try XCTUnwrap(WatchPacker.build(route: fixtureRoute(), features: fixtureFeatures()))
        packed.destinationName = "Hồ \"Gươm\" – Hoàn Kiếm, Hà Nội, Việt Nam rất dài rất dài"
        packed.mode = "moto"
        let messages = WatchPacker.messages(for: packed, routeId: 7)

        var kinds: [String] = []
        var routePoints: [[Int]] = []
        var turnCount = 0
        var startN = -1
        var roadsDecoded = 0, namesDecoded = 0, waterDecoded = 0, greenDecoded = 0, placesDecoded = 0
        var speeds: [[Int]] = []
        for (i, text) in messages.enumerated() {
            print("GOVIA_MSG " + text)
            XCTAssertLessThanOrEqual(text.utf8.count, WatchPacker.maxMessageBytes, "message \(i) too big")
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], "message \(i) is not JSON")
            let t = try XCTUnwrap(obj["t"] as? String)
            kinds.append(t)
            switch t {
            case "start":
                XCTAssertEqual(obj["v"] as? Int, 2)
                XCTAssertEqual(obj["id"] as? Int, 7)
                XCTAssertEqual(obj["md"] as? String, "moto")
                XCTAssertLessThanOrEqual((obj["dst"] as? String ?? "").count, 40)
                startN = try XCTUnwrap(obj["n"] as? Int)
            case "turns":
                turnCount += (obj["d"] as? [[Any]])?.count ?? 0
            case "route":
                let ints = try decodeInts(try XCTUnwrap(obj["z"] as? String))
                XCTAssertEqual(ints.count % 2, 0)
                var x = 0, y = 0
                for j in stride(from: 0, to: ints.count, by: 2) {
                    x += ints[j]; y += ints[j + 1]
                    routePoints.append([x, y])
                }
            case "roads":
                XCTAssertEqual(obj["id"] as? Int, 7)
                let ints = try decodeInts(try XCTUnwrap(obj["z"] as? String))
                var k = 0
                while k < ints.count {
                    let cls = ints[k], count = ints[k + 1]
                    XCTAssert((0...3).contains(cls)); XCTAssertGreaterThanOrEqual(count, 2)
                    k += 2 + count * 2
                    roadsDecoded += 1
                }
                XCTAssertEqual(k, ints.count, "roads message \(i) has trailing data")
            case "names":
                XCTAssertEqual(obj["id"] as? Int, 7)
                for entry in try XCTUnwrap(obj["d"] as? [[Any]]) {
                    XCTAssertNotNil(entry[0] as? String)
                    let pts = try decodeInts(try XCTUnwrap(entry[2] as? String))
                    XCTAssert(pts.count >= 4 && pts.count % 2 == 0)
                    namesDecoded += 1
                }
            case "spd":
                XCTAssertEqual(obj["id"] as? Int, 7)
                speeds += try XCTUnwrap(obj["d"] as? [[Int]])
            case "places":
                XCTAssertEqual(obj["id"] as? Int, 7)
                for entry in try XCTUnwrap(obj["d"] as? [[Any]]) {
                    XCTAssertEqual(entry.count, 4)
                    XCTAssertNotNil(entry[0] as? String); XCTAssertNotNil(entry[1] as? Int)
                    XCTAssertNotNil(entry[2] as? Int); XCTAssertNotNil(entry[3] as? String)
                    placesDecoded += 1
                }
            case "water", "green":
                if t == "green" { greenDecoded += 1 }
                XCTAssertEqual(obj["id"] as? Int, 7)
                let ints = try decodeInts(try XCTUnwrap(obj["z"] as? String))
                var k = 0
                while k < ints.count {
                    let count = ints[k]
                    XCTAssertGreaterThanOrEqual(count, 3)
                    k += 1 + count * 2
                    if t == "water" { waterDecoded += 1 }
                }
                XCTAssertEqual(k, ints.count)
            case "end":
                XCTAssertEqual(obj["id"] as? Int, 7)
            default:
                XCTFail("unknown message type \(t)")
            }
        }

        // Order: start, turns…, route…, end, then map detail.
        XCTAssertEqual(kinds.first, "start")
        let endIndex = try XCTUnwrap(kinds.firstIndex(of: "end"))
        XCTAssertEqual(startN, endIndex - 1, "start.n must count turns + route messages")
        XCTAssert(kinds[1..<endIndex].allSatisfy { $0 == "turns" || $0 == "route" })
        XCTAssert(kinds[(endIndex + 1)...].allSatisfy { ["spd", "roads", "names", "water", "green", "places"].contains($0) })
        XCTAssertEqual(kinds[endIndex + 1], "spd", "speed limits come right after the route")

        XCTAssertEqual(routePoints, packed.route, "route must decode to exactly what was packed")
        XCTAssertEqual(turnCount, packed.turns.count)
        XCTAssert(packed.turns.allSatisfy { $0.at >= 0 && $0.at < packed.route.count })
        XCTAssertGreaterThan(roadsDecoded, 0)
        XCTAssertEqual(namesDecoded, packed.names.count)
        XCTAssertEqual(waterDecoded, packed.water.count)
        XCTAssertGreaterThan(waterDecoded, 0)
        XCTAssertEqual(greenDecoded, 1)
        XCTAssertEqual(placesDecoded, WatchPacker.maxPlaces)
        XCTAssertLessThanOrEqual(packed.places.filter { $0.kind == "a" }.count, WatchPacker.maxAreas)
        XCTAssertFalse(packed.places.contains { $0.name == "Quá xa" })
        XCTAssertEqual(speeds, packed.speeds)
        XCTAssertEqual(speeds.first, [0, 50])
        XCTAssertEqual(speeds.map { $0[1] }.prefix(3), [50, 60, 0])
        print("GOVIA_SUMMARY messages=\(messages.count) bytes=\(messages.reduce(0) { $0 + $1.utf8.count }) route=\(routePoints.count) turns=\(turnCount) roads=\(roadsDecoded) names=\(namesDecoded) water=\(waterDecoded)")
    }

    func testSameNameWaysAreJoined() {
        let a = RoadLine(cls: 1, name: "Phố Huế", points: [coord(0, 0), coord(80, 0)])
        let b = RoadLine(cls: 2, name: "Phố Huế", points: [coord(160, 0), coord(80, 0)])   // reversed, touches a's end
        let c = RoadLine(cls: 1, name: "Phố Huế", points: [coord(0, 500), coord(80, 500)])  // separate stretch
        let d = RoadLine(cls: 3, name: nil, points: [coord(0, 0), coord(0, 80)])
        let joined = WatchPacker.joinNamed([a, b, c, d])
        XCTAssertEqual(joined.count, 2)
        XCTAssertEqual(joined.first?.points.count, 3)
        XCTAssertEqual(joined.first?.cls, 2)
    }

    func testMaxspeedParsing() {
        XCTAssertEqual(RoadsService.parseMaxspeed("50"), 50)
        XCTAssertEqual(RoadsService.parseMaxspeed(" 60 "), 60)
        XCTAssertEqual(RoadsService.parseMaxspeed("30 mph"), 48)
        XCTAssertEqual(RoadsService.parseMaxspeed("40;50"), 40)
        XCTAssertNil(RoadsService.parseMaxspeed("VN:urban"))
        XCTAssertNil(RoadsService.parseMaxspeed("none"))
        XCTAssertNil(RoadsService.parseMaxspeed(nil))
    }

    func testOverpassParsing() throws {
        let json = """
        {"elements":[
          {"type":"way","tags":{"highway":"primary","name":"Trần Phú","maxspeed":"50"},"geometry":[{"lat":21.0,"lon":105.8},{"lat":21.001,"lon":105.8}]},
          {"type":"way","tags":{"leisure":"park","name":"Công viên Thống Nhất"},"bounds":{"minlat":21.0,"minlon":105.8,"maxlat":21.002,"maxlon":105.802},
           "geometry":[{"lat":21.0,"lon":105.8},{"lat":21.002,"lon":105.8},{"lat":21.002,"lon":105.802},{"lat":21.0,"lon":105.8}]},
          {"type":"node","lat":21.01,"lon":105.81,"tags":{"place":"quarter","name":"Phường Hàng Bạc"}},
          {"type":"way","tags":{"amenity":"hospital","name":"Bệnh viện Việt Đức"},"bounds":{"minlat":21.0,"minlon":105.8,"maxlat":21.002,"maxlon":105.802},
           "geometry":[{"lat":21.0,"lon":105.8},{"lat":21.002,"lon":105.8},{"lat":21.002,"lon":105.802},{"lat":21.0,"lon":105.8}]},
          {"type":"way","tags":{"natural":"water"},"geometry":[{"lat":21.0,"lon":105.8},{"lat":21.002,"lon":105.8},{"lat":21.002,"lon":105.802},{"lat":21.0,"lon":105.8}]}
        ]}
        """
        let f = try RoadsService.parse(Data(json.utf8))
        XCTAssertEqual(f.roads.count, 1)
        XCTAssertEqual(f.roads.first?.maxspeed, 50)
        XCTAssertEqual(f.green.count, 1)
        XCTAssertEqual(f.water.count, 1)
        XCTAssertEqual(Set(f.places.map { $0.kind }), ["p", "a", "h"])
    }

    func testRouteWithoutMapDetail() throws {
        let packed = try XCTUnwrap(WatchPacker.build(route: fixtureRoute(), features: MapFeatures()))
        let messages = WatchPacker.messages(for: packed, routeId: 1)
        XCTAssertEqual(messages.last.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["t"] as? String, "end")
    }

    @MainActor
    func testWatchMessagesAreHandled() {
        // Malformed or unknown messages from the watch must not crash.
        let model = NavModel()
        for text in ["", "{", "null", "{\"t\":5}", "{\"t\":\"reroute\"}", "{\"t\":\"reroute\",\"at\":[1]}",
                     "{\"t\":\"ack\",\"id\":3}", "{\"t\":\"started\",\"id\":3}", "{\"t\":\"arrived\",\"id\":3}", "{\"t\":\"zzz\"}"] {
            model.handleWatchMessage(text)
        }
        XCTAssertEqual(model.sendStatus, "Đồng hồ báo đã đến nơi.")
        model.handleWatchMessage("{\"t\":\"ack\",\"id\":4}")
        XCTAssertEqual(model.sendStatus, "Đồng hồ đã nhận đủ lộ trình.")
    }

    func testRouteIsSentBeforeMapDetail() throws {
        // The link treats messages up to "end" as the route; a failure after that is only map detail.
        let packed = try XCTUnwrap(WatchPacker.build(route: fixtureRoute(), features: fixtureFeatures()))
        let messages = WatchPacker.messages(for: packed, routeId: 9)
        let core = HuaweiWatchLink.routeMessageCount(messages)
        XCTAssertTrue(messages[core - 1].hasPrefix("{\"t\":\"end\""))
        XCTAssertLessThan(core, messages.count, "fixture should have map detail after the route")
        for message in messages[core...] {
            XCTAssertFalse(message.hasPrefix("{\"t\":\"route\"") || message.hasPrefix("{\"t\":\"turns\""))
        }
    }

    func testSharedLinkParsing() {
        let url = URL(string: "https://www.google.com/maps/place/H%E1%BB%93+Ho%C3%A0n+Ki%E1%BA%BFm/@21.0287797,105.8498886,17z/data=!3m1!4b1!4m6!3m5!1s0x0:0x0!8m2!3d21.0287747!4d105.8524635")!
        let parsed = SharedLink.parse(url)
        XCTAssertEqual(parsed.place?.latitude ?? 0, 21.0287747, accuracy: 1e-6)
        XCTAssertEqual(parsed.name, "Hồ Hoàn Kiếm")
        XCTAssertEqual(SharedLink.queries(name: "", lines: ["TOXIC City, 62-63 Trần Văn Trứ, Hòa Cường, Đà Nẵng 550000"], extra: nil).first, "TOXIC City")
    }

    /// A name must never be sent for a road that did not fit in the road budget (it would float on an empty map).
    func testNamesOnlyForRoadsThatAreDrawn() {
        let origin = CLLocationCoordinate2D(latitude: 21.03, longitude: 105.85)
        func line(_ lat: Double, cls: Int, name: String) -> RoadLine {
            RoadLine(cls: cls, name: name, points: (0..<40).map {
                // Zigzag so simplification keeps many points.
                CLLocationCoordinate2D(latitude: lat + ($0 % 2 == 0 ? 0 : 0.0003), longitude: 105.85 + Double($0) * 0.0002)
            })
        }
        let big = line(21.030, cls: 3, name: "Tràng Tiền")
        let small = line(21.034, cls: 0, name: "Ngõ Nhỏ")
        let (packed, kept) = WatchPacker.fitRoads([small, big], origin: origin, budget: 45)
        XCTAssertEqual(packed.count, 1)
        XCTAssertEqual(kept.map { $0.name }, ["Tràng Tiền"])
        let names = WatchPacker.labels(for: kept, origin: origin, route: [(0, 0), (500, 0)]).map { $0.name }
        XCTAssertFalse(names.contains("Ngõ Nhỏ"))
        XCTAssertTrue(names.contains("Tràng Tiền"))
    }

    func testLivePositionAndViewportMessagesStayCompactAndValid() throws {
        let loc = CLLocation(coordinate: coord(120, 80), altitude: 5, horizontalAccuracy: 8,
                             verticalAccuracy: 10, course: 90, speed: 9.5, timestamp: Date())
        let pos = WatchPacker.positionMessage(location: loc, routeId: 12)
        XCTAssertLessThanOrEqual(pos.utf8.count, 140)
        let posObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(pos.utf8)) as? [String: Any])
        XCTAssertEqual(posObj["t"] as? String, "pos")
        XCTAssertEqual(posObj["id"] as? Int, 12)
        XCTAssertEqual(posObj["v"] as? Int, 34)
        XCTAssertEqual(posObj["h"] as? Int, 90)

        let vp = try XCTUnwrap(WatchPacker.viewportMessage(features: fixtureFeatures(), origin: origin,
                                                           center: loc.coordinate, heading: 90, routeId: 12))
        XCTAssertLessThanOrEqual(vp.utf8.count, WatchPacker.maxMessageBytes)
        let vpObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(vp.utf8)) as? [String: Any])
        XCTAssertEqual(vpObj["t"] as? String, "vp")
        XCTAssertFalse((vpObj["r"] as? String ?? "").isEmpty)

        // Long routes (e.g. 25 km, 1200 points) stay small with slimMessages so LiteOS never OOMs.
        let longPts = (0..<1200).map { coord(Double($0) * 20, Double(($0 % 3) * 18)) }
        let longRoute = RouteResult(coordinates: longPts, distance: 25_000, duration: 2_400,
                                    turns: [RouteTurn(direction: "arrive", distance: 25_000, street: "Đích", location: longPts.last!)])
        let builtLong = try XCTUnwrap(WatchPacker.build(route: longRoute, features: fixtureFeatures()))
        let slim = WatchPacker.slimMessages(for: builtLong, routeId: 15)
        XCTAssertLessThanOrEqual(slim.count, 8)
    }

    func testAdaptivePosAndRerouteClassification() throws {
        // Riding with off=1 and anchor stays <= 120 bytes and includes seq, ts, off, an.
        let fastLoc = CLLocation(coordinate: coord(120, 80), altitude: 5, horizontalAccuracy: 8,
                                 verticalAccuracy: 10, course: 90, speed: 12.0, timestamp: Date())
        let pos = WatchPacker.positionMessage(location: fastLoc, routeId: 7, seq: 42,
                                              lockedHeading: 88, off: 1, anchor: (140, 60))
        XCTAssertLessThanOrEqual(pos.utf8.count, 135)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(pos.utf8)) as? [String: Any])
        XCTAssertEqual(obj["seq"] as? Int, 42)
        XCTAssertEqual(obj["off"] as? Int, 1)
        XCTAssertEqual(obj["an"] as? [Int], [140, 60])

        // Slow/stopped (< 7 km/h) locks heading to prevent map spinning.
        let slowLoc = CLLocation(coordinate: coord(120, 80), altitude: 5, horizontalAccuracy: 8,
                                 verticalAccuracy: 10, course: 270, speed: 0.8, timestamp: Date())
        let slowPos = WatchPacker.positionMessage(location: slowLoc, routeId: 7, seq: 43,
                                                  lockedHeading: 182, off: 0, anchor: nil)
        let slowObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(slowPos.utf8)) as? [String: Any])
        XCTAssertEqual(slowObj["h"] as? Int, 182)

        // Case A: new route rejoins old route -> .rejoinOldRoute with <= 35 grey vertices.
        let oldCoords = (0...20).map { coord(Double($0) * 40, 0) }
        let newCoordsA = [coord(120, 60), coord(220, 45), coord(320, 0), coord(440, 0), coord(600, 0)]
        let caseA = WatchPacker.classifyReroute(oldCoords: oldCoords, newCoords: newCoordsA,
                                                newOrigin: newCoordsA[0], deviationOrigin: coord(120, 60))
        if case .rejoinOldRoute(_, let grey) = caseA {
            XCTAssertGreaterThanOrEqual(grey.count, 2)
            XCTAssertLessThanOrEqual(grey.count, 35)
        } else {
            XCTFail("Expected Case A rejoinOldRoute")
        }

        // Case B: new route branches away cleanly -> .branchNewDirection.
        let newCoordsB = (0...10).map { coord(120, 60 + Double($0) * 50) }
        let caseB = WatchPacker.classifyReroute(oldCoords: oldCoords, newCoords: newCoordsB,
                                                newOrigin: newCoordsB[0], deviationOrigin: coord(120, 60))
        if case .branchNewDirection = caseB {
            // ok
        } else {
            XCTFail("Expected Case B branchNewDirection")
        }
    }
}
