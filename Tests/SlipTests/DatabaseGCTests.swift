import XCTest
@testable import SlipCore

final class DatabaseGCTests: XCTestCase {
    private var tempDir: URL!
    private var blobStorage: BlobStorage!
    private var db: DatabaseManager!

    override func setUpWithError() throws {
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("slip-db-tests-\(UUID().uuidString)", isDirectory: true)
        blobStorage = BlobStorage(baseDirectory: tempDir.appendingPathComponent("Blobs"))
        db = try DatabaseManager(dbURL: tempDir.appendingPathComponent("test.sqlite"))
    }

    override func tearDown() {
        db = nil
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testDeduplicationPreservesSingleRowAndBumpsTimestamp() throws {
        let item1 = ClipItem(contentHash: "hash-abc", type: .text, plainText: "Hello Slip", lastUsedAt: 1000)
        let res1 = try db.upsertClipItem(item1)
        XCTAssertFalse(res1.wasDeduplicated)

        let item2 = ClipItem(contentHash: "hash-abc", type: .text, plainText: "Hello Slip", lastUsedAt: 2000)
        let res2 = try db.upsertClipItem(item2)
        XCTAssertTrue(res2.wasDeduplicated)
        XCTAssertEqual(res2.item.id, res1.item.id)

        let history = try db.fetchHistory()
        XCTAssertEqual(history.count, 1)
    }

    func testIndependentReferenceSemanticsAndBlobGC() throws {
        // Save a blob and link it to a clip item
        let blobData = Data("fake-png-bytes-12345".utf8)
        let blob = try blobStorage.saveBlob(data: blobData, mimeType: "image/png", fileExtension: "png")
        try db.insertBlobIfNeeded(blob)
        XCTAssertTrue(FileManager.default.fileExists(atPath: blobStorage.fileURL(for: blob.relativePath).path))

        let item = ClipItem(contentHash: "img-hash-1", type: .image, imageBlobId: blob.id)
        try db.upsertClipItem(item)

        let pinboard = try db.createPinboard(name: "Design", colorToken: .purple)
        try db.pinItems(itemIds: [item.id], toPinboard: pinboard.id)

        // 1. Delete from History -> Pinboard item AND blob must survive
        try db.removeFromHistory(itemIds: [item.id])
        XCTAssertEqual(try db.fetchHistory().count, 0)
        XCTAssertEqual(try db.fetchPinboardItems(pinboardId: pinboard.id).count, 1)
        XCTAssertEqual(try db.collectGarbageBlobs(blobStorage: blobStorage), 0)
        XCTAssertNotNil(try db.fetchBlob(id: blob.id))

        // 2. Unpin from Pinboard -> item is now unreferenced, must be purged AND blob GC'd
        try db.unpinItems(itemIds: [item.id], fromPinboard: pinboard.id)
        XCTAssertEqual(try db.fetchPinboardItems(pinboardId: pinboard.id).count, 0)
        XCTAssertNil(try db.fetchClipItem(id: item.id))

        let collected = try db.collectGarbageBlobs(blobStorage: blobStorage)
        XCTAssertEqual(collected, 1)
        XCTAssertNil(try db.fetchBlob(id: blob.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: blobStorage.fileURL(for: blob.relativePath).path))
    }

    func testFTS5SearchWithCustomTitlePriorityAndHexFallback() throws {
        let item1 = ClipItem(contentHash: "h1", type: .text, plainText: "Some generic notes about swift")
        let item2 = ClipItem(contentHash: "h2", type: .text, customTitle: "Swift Snippet", plainText: "println(42)")
        let item3 = ClipItem(contentHash: "h3", type: .color, plainText: "#FF5733")
        try db.upsertClipItem(item1)
        try db.upsertClipItem(item2)
        try db.upsertClipItem(item3)

        let swiftResults = try db.fetchHistory(searchQuery: "Swift")
        XCTAssertEqual(swiftResults.count, 2)
        // Custom title has BM25 weight 10.0 vs plain_text 2.0, so item2 ranks first
        XCTAssertEqual(swiftResults.first?.id, item2.id)

        // LIKE fallback for HEX substring
        let hexResults = try db.fetchHistory(searchQuery: "#FF57")
        XCTAssertEqual(hexResults.count, 1)
        XCTAssertEqual(hexResults.first?.id, item3.id)
    }

    func testStickyNoteAttachmentProtectedFromGC() throws {
        let blob = try blobStorage.saveBlob(data: Data("note-img".utf8), mimeType: "image/png", fileExtension: "png")
        try db.insertBlobIfNeeded(blob)

        let note = StickyNote(title: "Architecture", markdownContent: "![img](slip-blob://\(blob.id))")
        try db.saveStickyNote(note)
        try db.addNoteAttachment(NoteAttachment(noteId: note.id, blobId: blob.id, filename: "arch.png"))

        XCTAssertEqual(try db.collectGarbageBlobs(blobStorage: blobStorage), 0)

        try db.deleteStickyNote(id: note.id)
        XCTAssertEqual(try db.collectGarbageBlobs(blobStorage: blobStorage), 1)
    }

    func testUpdatePlainTextHandlesHashCollisionGracefully() throws {
        let item1 = ClipItem(contentHash: BlobStorage.sha256Hex("text:alpha"), type: .text, plainText: "alpha")
        let item2 = ClipItem(contentHash: BlobStorage.sha256Hex("text:beta"), type: .text, plainText: "beta")
        try db.upsertClipItem(item1)
        try db.upsertClipItem(item2)

        // Editing item2 to "alpha" must not throw UNIQUE constraint violation
        try db.updatePlainText(itemId: item2.id, newText: "alpha")
        let updated = try db.fetchClipItem(id: item2.id)
        XCTAssertEqual(updated?.plainText, "alpha")
    }

    func testLANWebTemplateDoesNotLeakContentWhenPasscodeEnabled() {
        let secretItem = ClipItem(contentHash: "s1", type: .text, plainText: "TOP_SECRET_LAN_PAYLOAD")
        let html = WebTemplates.renderPage(
            sessionToken: "tok123",
            payload: LANSharedPayload(items: [secretItem]),
            allowUpload: false,
            requiresPasscode: true,
            maxUploadMB: 100
        )
        XCTAssertFalse(html.contains("TOP_SECRET_LAN_PAYLOAD"), "Passcode-protected initial HTML must not contain shared content")

        let fragment = WebTemplates.renderCardsFragment(
            sessionToken: "tok123",
            payload: LANSharedPayload(items: [secretItem])
        )
        XCTAssertTrue(fragment.contains("TOP_SECRET_LAN_PAYLOAD"))
    }
}
