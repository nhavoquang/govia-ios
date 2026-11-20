import XCTest
@testable import GoVia

/// Huawei does not document the exact spelling of the watch fingerprint or the callback scheme,
/// so the phone tries each form. These pin the forms it tries.
final class WearEngineConfigTests: XCTestCase {
    private func config(fp: String, scheme: String = "govia-wearengine") -> WearEngineConfig {
        WearEngineConfig(clientId: "1", clientSecret: "s", schemeSecret: "x", callbackScheme: scheme, watchFingerprint: fp)
    }

    func testFingerprintIsTriedUpperLowerAndWithColons() {
        let hex = String(repeating: "ab12", count: 16)   // 64 hex digits
        let colons = "AB:12:" + String(repeating: "AB:12:", count: 15)
        let entered = config(fp: String(colons.dropLast()).lowercased()).fingerprintVariants
        XCTAssertEqual(entered, [hex.uppercased(), hex, String(colons.dropLast())])
    }

    func testUnusualFingerprintIsKeptAsEntered() {
        XCTAssertEqual(config(fp: "SOMETHING_ELSE").fingerprintVariants, ["SOMETHING_ELSE"])
    }

    func testSchemeIsTriedBareThenFull() {
        XCTAssertEqual(config(fp: "x").schemeVariants, ["govia-wearengine", "govia-wearengine://callback"])
        XCTAssertEqual(config(fp: "x", scheme: "govia-wearengine://callback").schemeVariants, ["govia-wearengine://callback"])
    }
}
