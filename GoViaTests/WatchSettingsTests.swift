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
        XCTAssertTrue(settings.needsSync)
        L10n.vietnamese = false
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(settings.message.utf8)) as? [String: Any])?["lg"] as? String, "en")
        L10n.vietnamese = true
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(settings.message.utf8)) as? [String: Any])?["lg"] as? String, "vi")

        // Values survive a restart.
        let again = WatchSettings(defaults: defaults)
        XCTAssertEqual(again.theme, .light)
        XCTAssertEqual(again.zoom, .far)
        XCTAssertFalse(again.vibrate)
    }
}
