import XCTest
@testable import SlipCore

final class TailscaleSyncTests: XCTestCase {
    func testTailscaleCGNATDetection() {
        XCTAssertTrue(TailscaleSyncManager.isTailscaleIPv4("100.64.0.1"))
        XCTAssertTrue(TailscaleSyncManager.isTailscaleIPv4("100.101.42.88"))
        XCTAssertTrue(TailscaleSyncManager.isTailscaleIPv4("100.127.255.254"))

        XCTAssertFalse(TailscaleSyncManager.isTailscaleIPv4("100.63.255.255"))
        XCTAssertFalse(TailscaleSyncManager.isTailscaleIPv4("100.128.0.1"))
        XCTAssertFalse(TailscaleSyncManager.isTailscaleIPv4("192.168.1.10"))
        XCTAssertFalse(TailscaleSyncManager.isTailscaleIPv4("10.0.0.1"))
    }

    func testKeyMaskingAndConstantTimeComparison() {
        let key = "ba573e97e911223344556677889900aabbccddeeff00112233445566770fbd98"
        let masked = TailscaleSyncManager.maskKey(key)
        XCTAssertEqual(masked, "ba573e97e9••••••••0fbd98")

        XCTAssertTrue(TailscaleSyncManager.constantTimeEqual(key, key))
        XCTAssertFalse(TailscaleSyncManager.constantTimeEqual(key, key + "x"))
        XCTAssertFalse(TailscaleSyncManager.constantTimeEqual(key, "ba573e97e911223344556677889900aabbccddeeff00112233445566770fbd99"))
        XCTAssertFalse(TailscaleSyncManager.constantTimeEqual("", ""))
    }

    func testPeerURLBuilder() {
        let url1 = TailscaleSyncManager.buildPeerBaseURL(peerAddress: "100.88.12.34", defaultPort: 9477)
        XCTAssertEqual(url1?.absoluteString, "http://100.88.12.34:9477")

        let url2 = TailscaleSyncManager.buildPeerBaseURL(peerAddress: "mac-studio.tail1234.ts.net", defaultPort: 9477)
        XCTAssertEqual(url2?.absoluteString, "http://mac-studio.tail1234.ts.net:9477")

        let url3 = TailscaleSyncManager.buildPeerBaseURL(peerAddress: "100.88.12.34:9500", defaultPort: 9477)
        XCTAssertEqual(url3?.absoluteString, "http://100.88.12.34:9500")

        XCTAssertNil(TailscaleSyncManager.buildPeerBaseURL(peerAddress: "   ", defaultPort: 9477))
    }

    func testSyncableTypeFilter() {
        XCTAssertTrue(TailscaleSyncManager.isSyncableType(.text))
        XCTAssertTrue(TailscaleSyncManager.isSyncableType(.link))
        XCTAssertTrue(TailscaleSyncManager.isSyncableType(.color))
        XCTAssertTrue(TailscaleSyncManager.isSyncableType(.rtf))
        XCTAssertTrue(TailscaleSyncManager.isSyncableType(.image))
        XCTAssertFalse(TailscaleSyncManager.isSyncableType(.file))
    }
}
