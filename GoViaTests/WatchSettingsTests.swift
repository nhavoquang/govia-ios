import XCTest
@testable import GoVia

@MainActor
final class WatchSettingsTests: XCTestCase {
    func testMessageIsValidJSONWithAllFields() throws {
        let defaults = UserDefaults(suiteName: "WatchSettingsTests")!
        defaults.removePersistentDomain(forName: "WatchSettingsTests")
        let settings = WatchSettings(defaults: defaults)
        settings.theme = .light
        settings.zoom = .far
        settings.vibrate = false

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(settings.message.utf8)) as? [String: Any])
        XCTAssertEqual(object["t"] as? String, "cfg")
        XCTAssertEqual(object["th"] as? String, "light")
        XCTAssertEqual(object["zm"] as? Int, 2)
        XCTAssertEqual(object["vb"] as? Int, 0)
        XCTAssertEqual(object["as"] as? Int, 1)
        XCTAssertEqual(object["ks"] as? Int, 1)
        XCTAssertEqual(object["ck"] as? Int, 0)
        XCTAssertEqual(object["cr"] as? [Int], [775, 46])
        XCTAssertEqual(object["cc"] as? [Int], [700, 200])
        XCTAssertTrue(settings.needsSync)
        settings.clockRect = CGPoint(x: 0.75, y: 0.5)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(settings.message.utf8)) as? [String: Any])?["cr"] as? [Int], [750, 500])
        settings.showClock = true
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(settings.message.utf8)) as? [String: Any])?["ck"] as? Int, 1)
        settings.showClock = false
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(settings.message.utf8)) as? [String: Any])?["ck"] as? Int, 0)
        L10n.vietnamese = false
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(settings.message.utf8)) as? [String: Any])?["lg"] as? String, "en")
        L10n.vietnamese = true
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(settings.message.utf8)) as? [String: Any])?["lg"] as? String, "vi")

        // Values survive a restart.
        let again = WatchSettings(defaults: defaults)
        XCTAssertEqual(again.theme, .light)
        XCTAssertEqual(again.zoom, .far)
        XCTAssertFalse(again.vibrate)
        XCTAssertEqual(again.clockRect, CGPoint(x: 0.75, y: 0.5))
        XCTAssertFalse(again.showClock)
    }

    func testClockAlwaysFitsInsideTheFace() {
        for shape in WatchSettings.FaceShape.allCases {
            let size = ClockZone.screen(shape)
            XCTAssertTrue(ClockZone.fits(CGPoint(x: ClockZone.defaultPoint(shape).x * size.width,
                                                 y: ClockZone.defaultPoint(shape).y * size.height), shape: shape), "\(shape) default")
            for wx in stride(from: -0.2, through: 1.2, by: 0.1) {
                for wy in stride(from: -0.2, through: 1.2, by: 0.05) {
                    let p = ClockZone.clamp(CGPoint(x: wx, y: wy), shape: shape)
                    XCTAssertTrue(ClockZone.fits(CGPoint(x: p.x * size.width, y: p.y * size.height), shape: shape), "\(shape) \(wx),\(wy)")
                    XCTAssertGreaterThanOrEqual(p.x * size.width - ClockZone.pill.width / 2, ClockZone.stripStart * size.width - 0.5)
                }
            }
        }
        // A point already inside the strip stays where the finger put it.
        let kept = ClockZone.clamp(CGPoint(x: 0.8, y: 0.5), shape: .rectangle)
        XCTAssertEqual(kept.x, 0.8, accuracy: 0.001)
        XCTAssertEqual(kept.y, 0.5, accuracy: 0.001)
    }
}
