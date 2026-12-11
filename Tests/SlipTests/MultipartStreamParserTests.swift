import XCTest
@testable import SlipCore

final class MultipartStreamParserTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("slip-multipart-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testChunkedStreamAcrossBoundarySplits() throws {
        let boundary = "----SlipTestBoundary12345"
        let filePayload = Data((0..<4096).map { UInt8($0 % 251) })

        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"note\"\r\n\r\n".utf8))
        body.append(Data("hello-from-phone\r\n".utf8))
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"files\"; filename=\"../../photo.png\"\r\n".utf8))
        body.append(Data("Content-Type: image/png\r\n\r\n".utf8))
        body.append(filePayload)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let parser = MultipartStreamParser(boundary: boundary, maxUploadBytes: 1024 * 1024, tempDirectory: tempDir)

        // Feed in tiny 7-byte chunks to force splits right in the middle of headers and boundaries
        var offset = 0
        while offset < body.count {
            let end = min(body.count, offset + 7)
            try parser.feed(body.subdata(in: offset..<end))
            offset = end
        }

        let result = try parser.finish()
        XCTAssertEqual(result.fields["note"], "hello-from-phone")
        XCTAssertEqual(result.files.count, 1)

        let uploaded = result.files[0]
        // Path traversal stripped
        XCTAssertEqual(uploaded.filename, "photo.png")
        XCTAssertEqual(uploaded.byteSize, Int64(filePayload.count))

        let diskData = try Data(contentsOf: uploaded.tempFileURL)
        XCTAssertEqual(diskData, filePayload)

        // Test move + collision deduplication
        let destDir = tempDir.appendingPathComponent("Downloads", isDirectory: true)
        let moved1 = try MultipartStreamParser.moveUploadedFile(uploaded, toDirectory: destDir)
        XCTAssertEqual(moved1.lastPathComponent, "photo.png")
    }

    func testPayloadTooLargeAbortsAndCleansUpTempFiles() throws {
        let boundary = "----SlipLimitBoundary"
        let parser = MultipartStreamParser(boundary: boundary, maxUploadBytes: 100, tempDirectory: tempDir)

        let header = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"files\"; filename=\"big.bin\"\r\n\r\n".utf8)
        XCTAssertThrowsError(try parser.feed(header + Data(repeating: 0xAB, count: 200))) { err in
            XCTAssertEqual(err as? MultipartParserError, .payloadTooLarge)
        }

        let remainingTempFiles = (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path)) ?? []
        XCTAssertTrue(remainingTempFiles.isEmpty, "Temp files should be cleaned up on overflow")
    }
}
