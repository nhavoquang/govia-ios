import XCTest
@testable import GoVia

final class VietnamSeaLabelsTests: XCTestCase {
    func testLabelsNameVietnam() {
        let texts = VietnamSeaLabels.labels.map(\.text)
        XCTAssertTrue(texts.contains("Quần đảo Hoàng Sa (Việt Nam)"))
        XCTAssertTrue(texts.contains("Quần đảo Trường Sa (Việt Nam)"))
        XCTAssertTrue(texts.contains("Biển Đông"))
    }

    func testForeignNamesAreHidden() {
        let keep = VietnamSeaLabels.keepPredicate
        XCTAssertFalse(keep.evaluate(with: ["name": "西沙群岛", "name:en": "Paracel Islands"]))
        XCTAssertFalse(keep.evaluate(with: ["name": "x", "name:en": "South China Sea"]))
        XCTAssertFalse(keep.evaluate(with: ["name": "Spratly Islands"]))
        XCTAssertTrue(keep.evaluate(with: ["name": "Côn Đảo", "name:en": "Con Dao"]))
    }
}
