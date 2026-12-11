import XCTest
@testable import SlipCore

final class SlipSmokeTests: XCTestCase {
    func testDesignTokens() {
        XCTAssertEqual(SlipDesign.panelHeight, 336)
        XCTAssertEqual(SlipDesign.cardWidth, 256)
        XCTAssertEqual(SlipDesign.cardHeight, 240)
    }
}
