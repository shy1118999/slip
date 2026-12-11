import Foundation
import AppKit
import Combine

public final class StickyNoteManager: ObservableObject {
    @Published public private(set) var notes: [StickyNote] = []
    @Published public private(set) var areAllNotesHidden: Bool = false

    private let database: DatabaseManager
    private let blobStorage: BlobStorage
    private let debounceLock = NSLock()
    private var saveDebounceTasks: [String: DispatchWorkItem] = [:]
    private var pendingNotesToSave: [String: StickyNote] = [:]

    public var onWindowSyncNeeded: (() -> Void)?

    public init(database: DatabaseManager, blobStorage: BlobStorage) {
        self.database = database
        self.blobStorage = blobStorage
        reloadNotes()
    }

    public func flushPendingSaves() {
        debounceLock.lock()
        let tasks = saveDebounceTasks
        saveDebounceTasks.removeAll()
        let pending = pendingNotesToSave
        pendingNotesToSave.removeAll()
        debounceLock.unlock()

        for (_, work) in tasks {
            work.cancel()
        }
        for (_, note) in pending {
            try? database.saveStickyNote(note)
        }
    }

    public func reloadNotes() {
        flushPendingSaves()
        let fetched = (try? database.fetchStickyNotes(includeArchived: true)) ?? []
        if Thread.isMainThread {
            self.notes = fetched
        } else {
            DispatchQueue.main.async {
                self.notes = fetched
            }
        }
    }

    @discardableResult
    public func createNote(
        title: String = "Untitled Note",
        markdown: String = "# New Note\n\n- [ ] ",
        theme: StickyNoteTheme = .yellow
    ) -> StickyNote {
        let offset = Double((notes.filter { !$0.isArchived }.count % 6) * 28)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let note = StickyNote(
            title: title,
            markdownContent: markdown,
            themeColor: theme,
            frameX: Double(screen.maxX - 360) - offset,
            frameY: Double(screen.maxY - 360) - offset,
            frameWidth: 320,
            frameHeight: 300
        )
        try? database.saveStickyNote(note)
        notes.insert(note, at: 0)
        if areAllNotesHidden {
            areAllNotesHidden = false
        }
        onWindowSyncNeeded?()
        return note
    }

    @discardableResult
    public func createNote(fromClipItem item: ClipItem) -> StickyNote {
        var markdown = ""
        let title = item.displayTitle

        switch item.type {
        case .text, .rtf, .color:
            if item.metadata?.isCode == true {
                markdown = "```\n\(item.plainText ?? "")\n```"
            } else {
                markdown = item.plainText ?? ""
            }
        case .link:
            let linkTitle = item.linkTitle ?? item.plainText ?? "Link"
            let url = item.plainText ?? ""
            markdown = "[\(linkTitle)](\(url))\n"
        case .file:
            markdown = item.filePaths.map { "- `\($0)`" }.joined(separator: "\n")
        case .image:
            if let blobId = item.imageBlobId {
                markdown = "![image](slip-blob://\(blobId))\n"
            }
        }

        let note = createNote(title: title, markdown: markdown)
        if item.type == .image, let blobId = item.imageBlobId {
            let attachment = NoteAttachment(noteId: note.id, blobId: blobId, filename: "\(blobId.prefix(8)).png")
            try? database.addNoteAttachment(attachment)
        }
        return note
    }

    public func updateNote(id: String, debounced: Bool = false, mutate: (inout StickyNote) -> Void) {
        guard var latest = notes.first(where: { $0.id == id }) else { return }
        mutate(&latest)
        updateNote(latest, debounced: debounced)
    }

    public func updateNote(_ note: StickyNote, debounced: Bool = false) {
        var updated = note
        updated.title = note.derivedTitle
        updated.updatedAt = Date.nowMillis

        if let idx = notes.firstIndex(where: { $0.id == updated.id }) {
            notes[idx] = updated
        } else {
            notes.insert(updated, at: 0)
        }

        if debounced {
            let noteId = updated.id
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.debounceLock.lock()
                let toSave = self.pendingNotesToSave.removeValue(forKey: noteId) ?? updated
                self.saveDebounceTasks.removeValue(forKey: noteId)
                self.debounceLock.unlock()
                try? self.database.saveStickyNote(toSave)
            }
            debounceLock.lock()
            let prev = saveDebounceTasks[noteId]
            pendingNotesToSave[noteId] = updated
            saveDebounceTasks[noteId] = work
            debounceLock.unlock()
            prev?.cancel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        } else {
            debounceLock.lock()
            let prev = saveDebounceTasks.removeValue(forKey: updated.id)
            pendingNotesToSave.removeValue(forKey: updated.id)
            debounceLock.unlock()
            prev?.cancel()
            try? database.saveStickyNote(updated)
        }
    }

    public func toggleCheckbox(at index: Int, noteId: String) {
        guard var note = notes.first(where: { $0.id == noteId }) else { return }
        note.markdownContent = MarkdownCheckboxHelper.toggleCheckbox(at: index, in: note.markdownContent)
        updateNote(note, debounced: true)
    }

    public func attachImage(data: Data, noteId: String, preferredExtension: String = "png") -> String? {
        let ext = preferredExtension.lowercased()
        let mime: String
        switch ext {
        case "jpg", "jpeg": mime = "image/jpeg"
        case "webp": mime = "image/webp"
        case "gif": mime = "image/gif"
        default: mime = "image/png"
        }
        guard let blob = try? blobStorage.saveBlob(data: data, mimeType: mime, fileExtension: ext) else {
            return nil
        }
        try? database.insertBlobIfNeeded(blob)
        let filename = "\(blob.id.prefix(10)).\(ext)"
        let attachment = NoteAttachment(noteId: noteId, blobId: blob.id, filename: filename)
        try? database.addNoteAttachment(attachment)
        return "![image](slip-blob://\(blob.id))"
    }

    public func archiveNote(id: String) {
        guard var note = notes.first(where: { $0.id == id }) else { return }
        note.isArchived = true
        note.isVisible = false
        updateNote(note)
        onWindowSyncNeeded?()
    }

    public func restoreNote(id: String) {
        guard var note = notes.first(where: { $0.id == id }) else { return }
        note.isArchived = false
        note.isVisible = true
        updateNote(note)
        areAllNotesHidden = false
        onWindowSyncNeeded?()
    }

    public func deleteNote(id: String) {
        debounceLock.lock()
        let prev = saveDebounceTasks.removeValue(forKey: id)
        pendingNotesToSave.removeValue(forKey: id)
        debounceLock.unlock()
        prev?.cancel()
        try? database.deleteStickyNote(id: id)
        notes.removeAll { $0.id == id }
        onWindowSyncNeeded?()
    }

    public func toggleHideAllNotes() {
        areAllNotesHidden.toggle()
        onWindowSyncNeeded?()
    }

    public func setAllNotesHidden(_ hidden: Bool) {
        areAllNotesHidden = hidden
        onWindowSyncNeeded?()
    }

    public func hasExportableAttachments(for note: StickyNote) -> Bool {
        let attachments = (try? database.fetchNoteAttachments(noteId: note.id)) ?? []
        return attachments.contains { note.markdownContent.contains("slip-blob://\($0.blobId)") }
    }

    /// Exports a sticky note as `.md` (or as a folder/zip bundle when it contains `slip-blob://` image attachments).
    public func exportNote(_ note: StickyNote, to destinationURL: URL, asZipIfAttachments: Bool = false) throws {
        let attachments = (try? database.fetchNoteAttachments(noteId: note.id)) ?? []
        let referencedAttachments = attachments.filter { note.markdownContent.contains("slip-blob://\($0.blobId)") }

        if referencedAttachments.isEmpty {
            try note.markdownContent.write(to: destinationURL, atomically: true, encoding: .utf8)
            return
        }

        let fm = FileManager.default
        var rewritten = note.markdownContent
        let bundleFolder: URL
        if asZipIfAttachments {
            bundleFolder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("slip-export-\(UUID().uuidString)", isDirectory: true)
        } else {
            bundleFolder = destinationURL.deletingPathExtension()
        }

        let assetsDir = bundleFolder.appendingPathComponent("assets", isDirectory: true)
        try fm.createDirectory(at: assetsDir, withIntermediateDirectories: true)

        for att in referencedAttachments {
            if let blob = try? database.fetchBlob(id: att.blobId) {
                let srcURL = blobStorage.fileURL(for: blob.relativePath)
                let safeFilename = (att.filename as NSString).lastPathComponent
                let dstURL = assetsDir.appendingPathComponent(safeFilename)
                if fm.fileExists(atPath: srcURL.path) {
                    try? fm.removeItem(at: dstURL)
                    try? fm.copyItem(at: srcURL, to: dstURL)
                    rewritten = rewritten.replacingOccurrences(of: "slip-blob://\(att.blobId)", with: "./assets/\(safeFilename)")
                }
            }
        }

        let safeBaseName = note.derivedTitle
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let mdFileURL = bundleFolder.appendingPathComponent("\(safeBaseName).md")
        try rewritten.write(to: mdFileURL, atomically: true, encoding: .utf8)

        if asZipIfAttachments {
            defer { try? fm.removeItem(at: bundleFolder) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", bundleFolder.path, destinationURL.path]
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                throw CocoaError(.fileWriteUnknown)
            }
        }
    }
}
