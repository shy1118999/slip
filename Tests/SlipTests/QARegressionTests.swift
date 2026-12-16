import XCTest
import AppKit
import Carbon.HIToolbox
@testable import SlipCore

final class QARegressionTests: XCTestCase {
    private var tempDir: URL!
    private var blobStorage: BlobStorage!
    private var db: DatabaseManager!

    override func setUpWithError() throws {
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("slip-qa-regression-\(UUID().uuidString)", isDirectory: true)
        blobStorage = BlobStorage(baseDirectory: tempDir.appendingPathComponent("Blobs"))
        db = try DatabaseManager(dbURL: tempDir.appendingPathComponent("test.sqlite"))
    }

    override func tearDown() {
        db = nil
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testBlobStoragePathTraversalBlocked() throws {
        XCTAssertNil(blobStorage.safeFileURL(for: "../../etc/passwd"))
        XCTAssertNil(blobStorage.safeFileURL(for: "/etc/passwd"))
        XCTAssertNil(blobStorage.safeFileURL(for: "ab/../../outside.txt"))
        XCTAssertNil(blobStorage.readData(relativePath: "../../etc/passwd"))

        let record = try blobStorage.saveBlob(
            data: Data("hello".utf8),
            mimeType: "image/png",
            fileExtension: "png/../../../evil"
        )
        XCTAssertFalse(record.relativePath.contains(".."))
        let resolved = blobStorage.safeFileURL(for: record.relativePath)
        XCTAssertNotNil(resolved)
        XCTAssertTrue(resolved!.path.hasPrefix(blobStorage.baseDirectory.standardizedFileURL.path + "/"))
    }

    func testDatabaseLikeWildcardEscapingAndPagination() throws {
        let item1 = ClipItem(contentHash: "like-1", type: .text, plainText: "plain alpha beta")
        let item2 = ClipItem(contentHash: "like-2", type: .text, plainText: "discount 50% off")
        let item3 = ClipItem(contentHash: "like-3", type: .text, plainText: "snake_case_var")
        try db.upsertClipItem(item1)
        try db.upsertClipItem(item2)
        try db.upsertClipItem(item3)

        let percentMatches = try db.fetchHistory(searchQuery: "%")
        XCTAssertEqual(percentMatches.map(\.id), [item2.id])

        let underscoreMatches = try db.fetchHistory(searchQuery: "_")
        XCTAssertEqual(underscoreMatches.map(\.id), [item3.id])

        // Offset past FTS5 results must NOT fall back to LIKE and return duplicates
        let page2 = try db.fetchHistory(limit: 10, offset: 5, searchQuery: "alpha")
        XCTAssertTrue(page2.isEmpty)

        // LIKE-only query (0 FTS5 matches) MUST still paginate properly on page 2+
        let item4 = ClipItem(contentHash: "like-4", type: .color, plainText: "#FF00AA", lastUsedAt: 2000)
        let item5 = ClipItem(contentHash: "like-5", type: .color, plainText: "#FF00BB", lastUsedAt: 1000)
        try db.upsertClipItem(item4)
        try db.upsertClipItem(item5)
        let likePage1 = try db.fetchHistory(limit: 1, offset: 0, searchQuery: "#FF00")
        let likePage2 = try db.fetchHistory(limit: 1, offset: 1, searchQuery: "#FF00")
        XCTAssertEqual(likePage1.map(\.id), [item4.id])
        XCTAssertEqual(likePage2.map(\.id), [item5.id])
    }

    func testDatabaseGCGracePeriodAndProtectedItems() throws {
        let blob = try blobStorage.saveBlob(data: Data("grace-test".utf8), mimeType: "image/png", fileExtension: "png")
        try db.insertBlobIfNeeded(blob)

        // Fresh orphan blob is protected when minAgeMs grace period is active
        XCTAssertEqual(try db.collectGarbageBlobs(blobStorage: blobStorage, minAgeMs: 60_000), 0)
        XCTAssertNotNil(try db.fetchBlob(id: blob.id))

        // Immediate manual GC (minAgeMs: 0) collects it
        XCTAssertEqual(try db.collectGarbageBlobs(blobStorage: blobStorage, minAgeMs: 0), 1)
        XCTAssertNil(try db.fetchBlob(id: blob.id))

        // Active Paste Stack item is protected from history expiration
        let oldProtected = ClipItem(contentHash: "old-prot", type: .text, plainText: "keep me", lastUsedAt: 1000)
        let oldExpired = ClipItem(contentHash: "old-exp", type: .text, plainText: "drop me", lastUsedAt: 1000)
        try db.upsertClipItem(oldProtected)
        try db.upsertClipItem(oldExpired)

        let expiredCount = try db.deleteExpiredHistory(
            olderThanTimestampMs: 5000,
            protectedItemIds: [oldProtected.id]
        )
        XCTAssertEqual(expiredCount, 1)
        XCTAssertNotNil(try db.fetchClipItem(id: oldProtected.id))
        XCTAssertNil(try db.fetchClipItem(id: oldExpired.id))
    }

    func testDatabaseAtomicMoveItems() throws {
        let item = ClipItem(contentHash: "move-1", type: .text, plainText: "moveable", inHistory: false)
        try db.upsertClipItem(item)
        let pbA = try db.createPinboard(name: "A", colorToken: .blue)
        let pbB = try db.createPinboard(name: "B", colorToken: .green)
        try db.pinItems(itemIds: [item.id], toPinboard: pbA.id)

        try db.moveItems(itemIds: [item.id], fromPinboard: pbA.id, toPinboard: pbB.id)
        XCTAssertEqual(try db.fetchPinboardItems(pinboardId: pbA.id).count, 0)
        XCTAssertEqual(try db.fetchPinboardItems(pinboardId: pbB.id).map(\.id), [item.id])
    }

    func testWebTemplatesXSSAndDeferredMediaSrc() {
        let xssLink = ClipItem(contentHash: "xss-1", type: .link, plainText: "javascript:alert(1)")
        let imgItem = ClipItem(contentHash: "img-1", type: .image, imageBlobId: "blob123")

        let fragment = WebTemplates.renderCardsFragment(
            sessionToken: "tok",
            payload: LANSharedPayload(items: [xssLink, imgItem]),
            deferMediaSrc: true
        )
        XCTAssertFalse(fragment.contains("href=\"javascript:"))
        XCTAssertFalse(fragment.contains(" src=\"/s/tok/blob/blob123\""))
        XCTAssertTrue(fragment.contains("data-src=\"/s/tok/blob/blob123\""))
    }

    func testMultipartFilenameSanitization() {
        XCTAssertFalse(MultipartStreamParser.sanitizeFilename("..").contains(".."))
        XCTAssertFalse(MultipartStreamParser.sanitizeFilename(".zshrc").hasPrefix("."))
        XCTAssertEqual(MultipartStreamParser.sanitizeFilename("C:\\Users\\test\\photo.png"), "photo.png")
        XCTAssertFalse(MultipartStreamParser.sanitizeFilename("a\r\nb.txt").contains("\r"))
        XCTAssertFalse(MultipartStreamParser.sanitizeFilename("a\r\nb.txt").contains("\n"))
    }

    func testLinkMetadataSSRFBlocksCGNATAndIPv4MappedIPv6() {
        XCTAssertFalse(LinkMetadataFetcher.isSafeToFetch(url: URL(string: "http://100.64.0.1/status")!))
        XCTAssertFalse(LinkMetadataFetcher.isSafeToFetch(url: URL(string: "http://[::ffff:127.0.0.1]/admin")!))
        XCTAssertTrue(LinkMetadataFetcher.isSafeToFetch(url: URL(string: "https://example.com/article")!))
    }

    func testColorParserRejectsOutOfRangeAlpha() {
        XCTAssertNil(ColorParser.parse("rgba(255, 0, 0, 1.5)"))
        XCTAssertNil(ColorParser.parse("hsla(120, 50%, 50%, 2.0)"))
        XCTAssertNotNil(ColorParser.parse("rgba(255, 0, 0, 0.5)"))
    }

    func testMarkdownCheckboxIgnoresBulletedLinksAndInlineBackticks() {
        let md = """
        - [x](https://example.com)
        ```inline```
        - [ ] Real task
        """
        let matches = MarkdownCheckboxHelper.findCheckboxes(in: md)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches[0].lineIndex, 2)
        XCTAssertFalse(matches[0].isChecked)
    }

    func testLANShareServerAndTailscaleDeinitDoNotCrash() {
        let settings = SlipSettings(defaults: UserDefaults(suiteName: "slip.qa.test.\(UUID().uuidString)")!)
        let pasteEngine = PasteEngine(database: db, blobStorage: blobStorage, settings: settings)
        autoreleasepool {
            let server = LANShareServer(database: db, blobStorage: blobStorage, pasteEngine: pasteEngine, settings: settings)
            let sync = TailscaleSyncManager(database: db, blobStorage: blobStorage, pasteEngine: pasteEngine, settings: settings)
            _ = (server.isRunning, sync.isListening)
        }
        // Reaching here without EXC_BAD_ACCESS proves deinit does not resurrect self
        XCTAssertTrue(true)
    }

    func testStickyNoteManagerFlushPendingSaves() throws {
        let manager = StickyNoteManager(database: db, blobStorage: blobStorage)
        let note = manager.createNote(title: "Draft", markdown: "Initial")
        manager.updateNote(id: note.id, debounced: true) { $0.markdownContent = "Updated before quit" }
        manager.flushPendingSaves()

        let stored = try db.fetchStickyNotes(includeArchived: true).first(where: { $0.id == note.id })
        XCTAssertEqual(stored?.markdownContent, "Updated before quit")
    }

    func testMultiDeviceSyncPeersPersistenceAndUpsert() {
        let suite = "slip.qa.peers.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let settings = SlipSettings(defaults: defaults)
        let pasteEngine = PasteEngine(database: db, blobStorage: blobStorage, settings: settings)
        let sync = TailscaleSyncManager(database: db, blobStorage: blobStorage, pasteEngine: pasteEngine, settings: settings)

        sync.addManualPeer(name: "MacBook Pro", address: "100.64.1.10", port: 9477, sharedKey: "aaaaaaaaaaaaaaaa")
        sync.addManualPeer(name: "Mac Studio", address: "192.168.1.50", port: 9477, sharedKey: "bbbbbbbbbbbbbbbb")
        XCTAssertEqual(settings.syncPeers.count, 2)
        XCTAssertTrue(sync.isAlreadyPaired(address: "100.64.1.10"))
        XCTAssertTrue(sync.isAlreadyPaired(address: "192.168.1.50"))

        // Reload from same UserDefaults suite to verify persistence
        let reloaded = SlipSettings(defaults: defaults)
        XCTAssertEqual(reloaded.syncPeers.count, 2)
        XCTAssertEqual(reloaded.syncPeers[0].name, "MacBook Pro")
        XCTAssertEqual(reloaded.syncPeers[1].name, "Mac Studio")
    }

    func testMainPanelHistorySignatureDetectsNewAndRecopiedClips() throws {
        let suite = "slip.qa.panel.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SlipSettings(defaults: defaults)
        let pasteEngine = PasteEngine(database: db, blobStorage: blobStorage, settings: settings)
        let vm = MainPanelViewModel(database: db, blobStorage: blobStorage, pasteEngine: pasteEngine, settings: settings)

        let item1 = ClipItem(contentHash: "sig-1", type: .text, plainText: "First", lastUsedAt: 1000)
        try db.upsertClipItem(item1)
        let sig1 = vm.latestHistorySignature()
        XCTAssertEqual(sig1, vm.latestHistorySignature())

        // Copying a newer item changes the head signature (triggers scroll-to-start)
        let item2 = ClipItem(contentHash: "sig-2", type: .text, plainText: "Second", lastUsedAt: 2000)
        try db.upsertClipItem(item2)
        let sig2 = vm.latestHistorySignature()
        XCTAssertNotEqual(sig1, sig2)

        // Re-copying the top item bumps lastUsedAt and also changes signature
        try db.touchLastUsed(itemId: item2.id)
        let sig3 = vm.latestHistorySignature()
        XCTAssertNotEqual(sig2, sig3)
    }

    func testSearchSelectAndCommandCCopiesSelectedItem() throws {
        let suite = "slip.qa.searchcopy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SlipSettings(defaults: defaults)
        settings.soundEffectsEnabled = false

        let testPasteboard = NSPasteboard.withUniqueName()
        defer { testPasteboard.releaseGlobally() }

        let itemAlpha1 = ClipItem(contentHash: "sc-1", type: .text, plainText: "alpha first", lastUsedAt: 3000)
        let itemAlpha2 = ClipItem(contentHash: "sc-2", type: .text, plainText: "alpha second", lastUsedAt: 2000)
        let itemBeta = ClipItem(contentHash: "sc-3", type: .text, plainText: "beta other", lastUsedAt: 4000)
        try db.upsertClipItem(itemBeta)
        try db.upsertClipItem(itemAlpha1)
        try db.upsertClipItem(itemAlpha2)

        let pasteEngine = PasteEngine(database: db, blobStorage: blobStorage, settings: settings, pasteboard: testPasteboard)
        var copiedTexts: [String] = []
        pasteEngine.onDidWriteItem = { item, _ in
            copiedTexts.append(item.plainText ?? "")
        }
        let vm = MainPanelViewModel(database: db, blobStorage: blobStorage, pasteEngine: pasteEngine, settings: settings)
        let controller = MainPanelController(viewModel: vm)

        // 1. Pre-select an unrelated item before searching
        vm.selectSingle(index: 0)
        XCTAssertEqual(vm.effectiveSelectedItems.map(\.id), [itemBeta.id])

        // 2. Type to search ("alpha") -> search is focused and debounce is pending
        vm.isSearchFocused = true
        vm.searchQuery = "alpha"

        // Pressing Cmd+C immediately (even while search is focused and debounce is pending, with no text selected in search field)
        // must flush pending search, reset stale selection, and copy the first matching result ("alpha first"), NOT "beta other".
        let cmdCEvent = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "c",
            charactersIgnoringModifiers: "c",
            isARepeat: false,
            keyCode: UInt16(kVK_ANSI_C)
        ))
        XCTAssertTrue(controller.handleKeyDown(cmdCEvent))
        XCTAssertEqual(copiedTexts, ["alpha first"])

        // 3. While search is focused, clicking the second search result must clear search focus and select that exact card
        vm.isSearchFocused = true
        XCTAssertEqual(vm.items.map(\.id), [itemAlpha1.id, itemAlpha2.id])
        vm.handleCardClick(itemId: itemAlpha2.id, isCommandPressed: false)
        XCTAssertFalse(vm.isSearchFocused)
        XCTAssertEqual(vm.effectiveSelectedItems.map(\.id), [itemAlpha2.id])

        // 4. Pressing Cmd+C must copy the clicked card ("alpha second")
        XCTAssertTrue(controller.handleKeyDown(cmdCEvent))
        XCTAssertEqual(copiedTexts, ["alpha first", "alpha second"])
    }

    func testTypeToSearchCollapsesAutoSelectionAndBuffersFastKeystrokes() throws {
        let suite = "slip.qa.typetosearch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SlipSettings(defaults: defaults)
        settings.soundEffectsEnabled = false

        let testPasteboard = NSPasteboard.withUniqueName()
        defer { testPasteboard.releaseGlobally() }

        let pasteEngine = PasteEngine(database: db, blobStorage: blobStorage, settings: settings, pasteboard: testPasteboard)
        let vm = MainPanelViewModel(database: db, blobStorage: blobStorage, pasteEngine: pasteEngine, settings: settings)
        let controller = MainPanelController(viewModel: vm)

        let keyP = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "p",
            charactersIgnoringModifiers: "p",
            isARepeat: false,
            keyCode: UInt16(kVK_ANSI_P)
        ))
        let keyA = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: UInt16(kVK_ANSI_A)
        ))

        // 1. Typing 'p' starts search and focuses search field
        XCTAssertTrue(controller.handleKeyDown(keyP))
        XCTAssertTrue(vm.isSearchFocused)
        XCTAssertEqual(vm.searchQuery, "p")

        // 2. Typing 'a' before NSTextView is mounted buffers directly into searchQuery
        XCTAssertTrue(controller.handleKeyDown(keyA))
        XCTAssertEqual(vm.searchQuery, "pa")

        // 3. Simulate AppKit NSTextField auto-selecting all text ("pa") upon becoming first responder
        let mockEditor = NSTextView(frame: NSRect(x: 0, y: 0, width: 170, height: 22))
        mockEditor.string = "pa"
        mockEditor.selectedRange = NSRange(location: 0, length: 2)
        controller.panel.contentView = mockEditor
        XCTAssertTrue(controller.panel.makeFirstResponder(mockEditor))
        XCTAssertEqual(mockEditor.selectedRange(), NSRange(location: 0, length: 2))

        // Next keystroke must collapse the auto-selection to the end BEFORE AppKit processes it
        let keyS = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "s",
            charactersIgnoringModifiers: "s",
            isARepeat: false,
            keyCode: UInt16(kVK_ANSI_S)
        ))
        XCTAssertFalse(controller.handleKeyDown(keyS))
        XCTAssertEqual(mockEditor.selectedRange(), NSRange(location: 2, length: 0))
    }
}
