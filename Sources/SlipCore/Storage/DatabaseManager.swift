import Foundation
import SQLite3

public enum DatabaseError: Error, LocalizedError {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case executeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        case .stepFailed(let msg): return "SQLite step failed: \(msg)"
        case .executeFailed(let msg): return "SQLite execute failed: \(msg)"
        }
    }
}

public struct UpsertClipResult: Sendable {
    public let item: ClipItem
    public let wasDeduplicated: Bool
}

public final class DatabaseManager: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.slip.database.serial")
    private var db: OpaquePointer?
    public let dbPath: String

    private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(dbURL: URL? = nil) throws {
        let resolvedPath: String
        if let dbURL {
            if dbURL.path == ":memory:" {
                resolvedPath = ":memory:"
            } else {
                try FileManager.default.createDirectory(
                    at: dbURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                resolvedPath = dbURL.path
            }
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let dir = appSupport.appendingPathComponent("Slip", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            resolvedPath = dir.appendingPathComponent("slip.sqlite").path
        }

        self.dbPath = resolvedPath

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(resolvedPath, &handle, flags, nil) != SQLITE_OK {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            sqlite3_close(handle)
            throw DatabaseError.openFailed(msg)
        }
        self.db = handle

        try queue.sync {
            try self.configurePragmas()
            try self.migrate()
        }
    }

    deinit {
        queue.sync {
            if let db {
                sqlite3_close(db)
                self.db = nil
            }
        }
    }

    // MARK: - Setup & Migrations

    private func configurePragmas() throws {
        try execUnlocked("PRAGMA foreign_keys = ON;")
        if dbPath != ":memory:" {
            try execUnlocked("PRAGMA journal_mode = WAL;")
            try execUnlocked("PRAGMA synchronous = NORMAL;")
        }
        try execUnlocked("PRAGMA busy_timeout = 5000;")
    }

    private func migrate() throws {
        let schemaSQL = """
        CREATE TABLE IF NOT EXISTS clip_items (
            id TEXT PRIMARY KEY,
            content_hash TEXT NOT NULL UNIQUE,
            type TEXT NOT NULL,
            custom_title TEXT,
            plain_text TEXT,
            rtf_blob_id TEXT,
            image_blob_id TEXT,
            thumb_blob_id TEXT,
            link_title TEXT,
            link_desc TEXT,
            link_favicon_blob_id TEXT,
            meta_json TEXT,
            source_bundle_id TEXT,
            source_app_name TEXT,
            in_history INTEGER NOT NULL DEFAULT 1,
            created_at INTEGER NOT NULL,
            last_used_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_clip_history ON clip_items(in_history, last_used_at DESC);
        CREATE INDEX IF NOT EXISTS idx_clip_type ON clip_items(type);
        CREATE INDEX IF NOT EXISTS idx_clip_source ON clip_items(source_bundle_id);

        CREATE VIRTUAL TABLE IF NOT EXISTS clip_fts USING fts5(
            clip_id UNINDEXED,
            custom_title,
            plain_text,
            link_title,
            source_app_name,
            tokenize = 'unicode61 remove_diacritics 2'
        );

        CREATE TABLE IF NOT EXISTS pinboards (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            color_token TEXT NOT NULL,
            sort_order INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS pinboard_items (
            pinboard_id TEXT NOT NULL,
            clip_item_id TEXT NOT NULL,
            sort_order INTEGER NOT NULL,
            pinned_at INTEGER NOT NULL,
            PRIMARY KEY (pinboard_id, clip_item_id),
            FOREIGN KEY (pinboard_id) REFERENCES pinboards(id) ON DELETE CASCADE,
            FOREIGN KEY (clip_item_id) REFERENCES clip_items(id) ON DELETE CASCADE
        );

        CREATE TABLE IF NOT EXISTS blobs (
            id TEXT PRIMARY KEY,
            relative_path TEXT NOT NULL,
            byte_size INTEGER NOT NULL,
            mime_type TEXT NOT NULL,
            created_at INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS sticky_notes (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            markdown_content TEXT NOT NULL,
            theme_color TEXT NOT NULL,
            frame_x REAL NOT NULL,
            frame_y REAL NOT NULL,
            frame_width REAL NOT NULL,
            frame_height REAL NOT NULL,
            opacity REAL NOT NULL DEFAULT 0.96,
            font_size REAL NOT NULL DEFAULT 13.0,
            is_always_on_top INTEGER NOT NULL DEFAULT 1,
            is_all_spaces INTEGER NOT NULL DEFAULT 1,
            is_collapsed INTEGER NOT NULL DEFAULT 0,
            is_visible INTEGER NOT NULL DEFAULT 1,
            is_archived INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );

        CREATE TABLE IF NOT EXISTS note_attachments (
            id TEXT PRIMARY KEY,
            note_id TEXT NOT NULL,
            blob_id TEXT NOT NULL,
            filename TEXT NOT NULL,
            FOREIGN KEY (note_id) REFERENCES sticky_notes(id) ON DELETE CASCADE
        );

        CREATE INDEX IF NOT EXISTS idx_pinboard_items_clip ON pinboard_items(clip_item_id);
        CREATE INDEX IF NOT EXISTS idx_note_attachments_note ON note_attachments(note_id);
        CREATE INDEX IF NOT EXISTS idx_note_attachments_blob ON note_attachments(blob_id);
        """
        try execUnlocked(schemaSQL)
    }

    // MARK: - Low-level SQLite Helpers

    private func lastErrorMessage() -> String {
        guard let db else { return "Database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    private func execUnlocked(_ sql: String) throws {
        guard let db else { throw DatabaseError.executeFailed("Database closed") }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? lastErrorMessage()
            sqlite3_free(errMsg)
            throw DatabaseError.executeFailed(message)
        }
    }

    private func withTransactionUnlocked<T>(_ body: () throws -> T) throws -> T {
        try execUnlocked("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let result = try body()
            try execUnlocked("COMMIT;")
            return result
        } catch {
            try? execUnlocked("ROLLBACK;")
            throw error
        }
    }

    private func prepareUnlocked(_ sql: String) throws -> OpaquePointer {
        guard let db else { throw DatabaseError.prepareFailed("Database closed") }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            throw DatabaseError.prepareFailed("\(lastErrorMessage()) | SQL: \(sql)")
        }
        return stmt!
    }

    private func bindText(_ stmt: OpaquePointer, index: Int32, value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let ptr = sqlite3_column_text(stmt, index) else {
            return nil
        }
        return String(cString: ptr)
    }

    private func readClipItem(_ stmt: OpaquePointer) -> ClipItem {
        ClipItem(
            id: columnString(stmt, index: 0) ?? "",
            contentHash: columnString(stmt, index: 1) ?? "",
            type: ClipItemType(rawValue: columnString(stmt, index: 2) ?? "text") ?? .text,
            customTitle: columnString(stmt, index: 3),
            plainText: columnString(stmt, index: 4),
            rtfBlobId: columnString(stmt, index: 5),
            imageBlobId: columnString(stmt, index: 6),
            thumbBlobId: columnString(stmt, index: 7),
            linkTitle: columnString(stmt, index: 8),
            linkDesc: columnString(stmt, index: 9),
            linkFaviconBlobId: columnString(stmt, index: 10),
            metaJSON: columnString(stmt, index: 11),
            sourceBundleId: columnString(stmt, index: 12),
            sourceAppName: columnString(stmt, index: 13),
            inHistory: sqlite3_column_int(stmt, 14) != 0,
            createdAt: sqlite3_column_int64(stmt, 15),
            lastUsedAt: sqlite3_column_int64(stmt, 16),
            updatedAt: sqlite3_column_int64(stmt, 17)
        )
    }

    private let clipSelectColumns = """
        c.id, c.content_hash, c.type, c.custom_title, c.plain_text,
        c.rtf_blob_id, c.image_blob_id, c.thumb_blob_id,
        c.link_title, c.link_desc, c.link_favicon_blob_id, c.meta_json,
        c.source_bundle_id, c.source_app_name, c.in_history,
        c.created_at, c.last_used_at, c.updated_at
    """

    // MARK: - Clip Items CRUD & Deduplication

    @discardableResult
    public func upsertClipItem(_ item: ClipItem) throws -> UpsertClipResult {
        try queue.sync {
            try withTransactionUnlocked {
                // Check if content_hash already exists
                let checkStmt = try prepareUnlocked("SELECT \(clipSelectColumns) FROM clip_items c WHERE c.content_hash = ? LIMIT 1;")
                defer { sqlite3_finalize(checkStmt) }
                bindText(checkStmt, index: 1, value: item.contentHash)

                if sqlite3_step(checkStmt) == SQLITE_ROW {
                    var existing = readClipItem(checkStmt)
                    let now = Date.nowMillis
                    existing.inHistory = true
                    existing.lastUsedAt = now
                    existing.updatedAt = now
                    if let bundle = item.sourceBundleId { existing.sourceBundleId = bundle }
                    if let appName = item.sourceAppName { existing.sourceAppName = appName }

                    let updateStmt = try prepareUnlocked("""
                        UPDATE clip_items
                        SET in_history = 1, last_used_at = ?, updated_at = ?, source_bundle_id = ?, source_app_name = ?
                        WHERE id = ?;
                    """)
                    defer { sqlite3_finalize(updateStmt) }
                    sqlite3_bind_int64(updateStmt, 1, existing.lastUsedAt)
                    sqlite3_bind_int64(updateStmt, 2, existing.updatedAt)
                    bindText(updateStmt, index: 3, value: existing.sourceBundleId)
                    bindText(updateStmt, index: 4, value: existing.sourceAppName)
                    bindText(updateStmt, index: 5, value: existing.id)
                    guard sqlite3_step(updateStmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(lastErrorMessage())
                    }
                    try refreshFTSUnlocked(for: existing)
                    return UpsertClipResult(item: existing, wasDeduplicated: true)
                }

                // Insert new clip item
                let insertStmt = try prepareUnlocked("""
                    INSERT INTO clip_items (
                        id, content_hash, type, custom_title, plain_text,
                        rtf_blob_id, image_blob_id, thumb_blob_id,
                        link_title, link_desc, link_favicon_blob_id, meta_json,
                        source_bundle_id, source_app_name, in_history,
                        created_at, last_used_at, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """)
                defer { sqlite3_finalize(insertStmt) }
                bindText(insertStmt, index: 1, value: item.id)
                bindText(insertStmt, index: 2, value: item.contentHash)
                bindText(insertStmt, index: 3, value: item.type.rawValue)
                bindText(insertStmt, index: 4, value: item.customTitle)
                bindText(insertStmt, index: 5, value: item.plainText)
                bindText(insertStmt, index: 6, value: item.rtfBlobId)
                bindText(insertStmt, index: 7, value: item.imageBlobId)
                bindText(insertStmt, index: 8, value: item.thumbBlobId)
                bindText(insertStmt, index: 9, value: item.linkTitle)
                bindText(insertStmt, index: 10, value: item.linkDesc)
                bindText(insertStmt, index: 11, value: item.linkFaviconBlobId)
                bindText(insertStmt, index: 12, value: item.metaJSON)
                bindText(insertStmt, index: 13, value: item.sourceBundleId)
                bindText(insertStmt, index: 14, value: item.sourceAppName)
                sqlite3_bind_int(insertStmt, 15, item.inHistory ? 1 : 0)
                sqlite3_bind_int64(insertStmt, 16, item.createdAt)
                sqlite3_bind_int64(insertStmt, 17, item.lastUsedAt)
                sqlite3_bind_int64(insertStmt, 18, item.updatedAt)

                guard sqlite3_step(insertStmt) == SQLITE_DONE else {
                    throw DatabaseError.stepFailed(lastErrorMessage())
                }
                try refreshFTSUnlocked(for: item)
                return UpsertClipResult(item: item, wasDeduplicated: false)
            }
        }
    }

    private func refreshFTSUnlocked(for item: ClipItem) throws {
        let delStmt = try prepareUnlocked("DELETE FROM clip_fts WHERE clip_id = ?;")
        defer { sqlite3_finalize(delStmt) }
        bindText(delStmt, index: 1, value: item.id)
        _ = sqlite3_step(delStmt)

        let insStmt = try prepareUnlocked("""
            INSERT INTO clip_fts (clip_id, custom_title, plain_text, link_title, source_app_name)
            VALUES (?, ?, ?, ?, ?);
        """)
        defer { sqlite3_finalize(insStmt) }
        bindText(insStmt, index: 1, value: item.id)
        bindText(insStmt, index: 2, value: item.customTitle ?? "")
        bindText(insStmt, index: 3, value: item.plainText ?? "")
        bindText(insStmt, index: 4, value: item.linkTitle ?? "")
        bindText(insStmt, index: 5, value: item.sourceAppName ?? "")
        guard sqlite3_step(insStmt) == SQLITE_DONE else {
            throw DatabaseError.stepFailed(lastErrorMessage())
        }
    }

    public func fetchClipItem(id: String) throws -> ClipItem? {
        try queue.sync {
            try fetchClipItemUnlocked(id: id)
        }
    }

    private func fetchClipItemUnlocked(id: String) throws -> ClipItem? {
        let stmt = try prepareUnlocked("SELECT \(clipSelectColumns) FROM clip_items c WHERE c.id = ? LIMIT 1;")
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: id)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return readClipItem(stmt)
        }
        return nil
    }

    public func fetchHistory(
        limit: Int = 50,
        offset: Int = 0,
        typeFilter: ClipItemType? = nil,
        sourceBundleId: String? = nil,
        searchQuery: String? = nil
    ) throws -> [ClipItem] {
        try queue.sync {
            let trimmed = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                return try searchClipsUnlocked(
                    query: trimmed,
                    scope: .history,
                    typeFilter: typeFilter,
                    sourceBundleId: sourceBundleId,
                    limit: limit,
                    offset: offset
                )
            }

            var clauses = ["c.in_history = 1"]
            var params: [String] = []
            if let typeFilter {
                clauses.append("c.type = ?")
                params.append(typeFilter.rawValue)
            }
            if let sourceBundleId, !sourceBundleId.isEmpty {
                clauses.append("c.source_bundle_id = ?")
                params.append(sourceBundleId)
            }

            let sql = """
                SELECT \(clipSelectColumns)
                FROM clip_items c
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY c.last_used_at DESC
                LIMIT ? OFFSET ?;
            """
            let stmt = try prepareUnlocked(sql)
            defer { sqlite3_finalize(stmt) }
            for (idx, val) in params.enumerated() {
                bindText(stmt, index: Int32(idx + 1), value: val)
            }
            sqlite3_bind_int(stmt, Int32(params.count + 1), Int32(limit))
            sqlite3_bind_int(stmt, Int32(params.count + 2), Int32(offset))

            var results: [ClipItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                results.append(readClipItem(stmt))
            }
            return results
        }
    }

    public func fetchPinboardItems(
        pinboardId: String,
        limit: Int = 100,
        offset: Int = 0,
        typeFilter: ClipItemType? = nil,
        sourceBundleId: String? = nil,
        searchQuery: String? = nil
    ) throws -> [ClipItem] {
        try queue.sync {
            let trimmed = searchQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty {
                return try searchClipsUnlocked(
                    query: trimmed,
                    scope: .pinboard(pinboardId),
                    typeFilter: typeFilter,
                    sourceBundleId: sourceBundleId,
                    limit: limit,
                    offset: offset
                )
            }

            var clauses = ["pi.pinboard_id = ?"]
            var params: [String] = [pinboardId]
            if let typeFilter {
                clauses.append("c.type = ?")
                params.append(typeFilter.rawValue)
            }
            if let sourceBundleId, !sourceBundleId.isEmpty {
                clauses.append("c.source_bundle_id = ?")
                params.append(sourceBundleId)
            }

            let sql = """
                SELECT \(clipSelectColumns)
                FROM clip_items c
                INNER JOIN pinboard_items pi ON pi.clip_item_id = c.id
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY pi.sort_order ASC, pi.pinned_at DESC
                LIMIT ? OFFSET ?;
            """
            let stmt = try prepareUnlocked(sql)
            defer { sqlite3_finalize(stmt) }
            for (idx, val) in params.enumerated() {
                bindText(stmt, index: Int32(idx + 1), value: val)
            }
            sqlite3_bind_int(stmt, Int32(params.count + 1), Int32(limit))
            sqlite3_bind_int(stmt, Int32(params.count + 2), Int32(offset))

            var results: [ClipItem] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                results.append(readClipItem(stmt))
            }
            return results
        }
    }

    public func searchGlobal(
        query: String,
        typeFilter: ClipItemType? = nil,
        sourceBundleId: String? = nil,
        limit: Int = 100,
        offset: Int = 0
    ) throws -> [ClipItem] {
        try queue.sync {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                var clauses: [String] = []
                var params: [String] = []
                if let typeFilter {
                    clauses.append("c.type = ?")
                    params.append(typeFilter.rawValue)
                }
                if let sourceBundleId, !sourceBundleId.isEmpty {
                    clauses.append("c.source_bundle_id = ?")
                    params.append(sourceBundleId)
                }
                let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
                let sql = """
                    SELECT \(clipSelectColumns)
                    FROM clip_items c
                    \(whereClause)
                    ORDER BY c.last_used_at DESC
                    LIMIT ? OFFSET ?;
                """
                let stmt = try prepareUnlocked(sql)
                defer { sqlite3_finalize(stmt) }
                for (idx, val) in params.enumerated() {
                    bindText(stmt, index: Int32(idx + 1), value: val)
                }
                sqlite3_bind_int(stmt, Int32(params.count + 1), Int32(limit))
                sqlite3_bind_int(stmt, Int32(params.count + 2), Int32(offset))
                var results: [ClipItem] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    results.append(readClipItem(stmt))
                }
                return results
            }

            return try searchClipsUnlocked(
                query: trimmed,
                scope: .global,
                typeFilter: typeFilter,
                sourceBundleId: sourceBundleId,
                limit: limit,
                offset: offset
            )
        }
    }

    private enum SearchScope {
        case history
        case pinboard(String)
        case global
    }

    private func buildFTSQuery(from raw: String) -> String? {
        let tokens = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .map { token -> String in
                let cleaned = token.replacingOccurrences(of: "\"", with: "")
                return cleaned
            }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    private func searchClipsUnlocked(
        query: String,
        scope: SearchScope,
        typeFilter: ClipItemType?,
        sourceBundleId: String?,
        limit: Int,
        offset: Int
    ) throws -> [ClipItem] {
        // Try FTS5 with BM25 first; if FTS5 returns nothing (e.g., partial symbol like "#FF57"), fall back to LIKE
        if let ftsExpr = buildFTSQuery(from: query) {
            var joins = ["INNER JOIN clip_fts f ON f.clip_id = c.id"]
            var clauses = ["clip_fts MATCH ?"]
            var params: [String] = [ftsExpr]

            switch scope {
            case .history:
                clauses.append("c.in_history = 1")
            case .pinboard(let pbId):
                joins.append("INNER JOIN pinboard_items pi ON pi.clip_item_id = c.id")
                clauses.append("pi.pinboard_id = ?")
                params.append(pbId)
            case .global:
                break
            }

            if let typeFilter {
                clauses.append("c.type = ?")
                params.append(typeFilter.rawValue)
            }
            if let sourceBundleId, !sourceBundleId.isEmpty {
                clauses.append("c.source_bundle_id = ?")
                params.append(sourceBundleId)
            }

            // bm25 weights: clip_id (0.0 unindexed), custom_title (10.0), plain_text (2.0), link_title (3.0), source_app_name (1.0)
            let sql = """
                SELECT \(clipSelectColumns)
                FROM clip_items c
                \(joins.joined(separator: " "))
                WHERE \(clauses.joined(separator: " AND "))
                ORDER BY bm25(clip_fts, 0.0, 10.0, 2.0, 3.0, 1.0) ASC, c.last_used_at DESC
                LIMIT ? OFFSET ?;
            """
            if let stmt = try? prepareUnlocked(sql) {
                defer { sqlite3_finalize(stmt) }
                for (idx, val) in params.enumerated() {
                    bindText(stmt, index: Int32(idx + 1), value: val)
                }
                sqlite3_bind_int64(stmt, Int32(params.count + 1), Int64(limit))
                sqlite3_bind_int64(stmt, Int32(params.count + 2), Int64(offset))

                var ftsResults: [ClipItem] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    ftsResults.append(readClipItem(stmt))
                }
                if !ftsResults.isEmpty {
                    return ftsResults
                }
                if offset > 0 {
                    // Check if FTS5 has any match at offset 0: if so, pagination is exhausted (don't switch engines to LIKE).
                    // If FTS5 has 0 total matches (e.g. substring/HEX/punctuation query), fall through to LIKE pagination.
                    let existsSQL = """
                        SELECT 1
                        FROM clip_fts
                        INNER JOIN clip_items c ON c.id = clip_fts.clip_id
                        \(joins.joined(separator: " "))
                        WHERE \(clauses.joined(separator: " AND "))
                        LIMIT 1;
                    """
                    if let existsStmt = try? prepareUnlocked(existsSQL) {
                        defer { sqlite3_finalize(existsStmt) }
                        for (idx, val) in params.enumerated() {
                            bindText(existsStmt, index: Int32(idx + 1), value: val)
                        }
                        if sqlite3_step(existsStmt) == SQLITE_ROW {
                            return []
                        }
                    }
                }
            }
        }

        // Substring LIKE fallback (handles HEX codes like #FF5733, URL fragments, etc.)
        let escapedQuery = query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        let likePattern = "%\(escapedQuery)%"
        var joins: [String] = []
        var clauses = [
            "(COALESCE(c.custom_title, '') LIKE ? ESCAPE '\\' OR COALESCE(c.plain_text, '') LIKE ? ESCAPE '\\' OR COALESCE(c.link_title, '') LIKE ? ESCAPE '\\' OR COALESCE(c.source_app_name, '') LIKE ? ESCAPE '\\')"
        ]
        var params: [String] = [likePattern, likePattern, likePattern, likePattern]

        switch scope {
        case .history:
            clauses.append("c.in_history = 1")
        case .pinboard(let pbId):
            joins.append("INNER JOIN pinboard_items pi ON pi.clip_item_id = c.id")
            clauses.append("pi.pinboard_id = ?")
            params.append(pbId)
        case .global:
            break
        }

        if let typeFilter {
            clauses.append("c.type = ?")
            params.append(typeFilter.rawValue)
        }
        if let sourceBundleId, !sourceBundleId.isEmpty {
            clauses.append("c.source_bundle_id = ?")
            params.append(sourceBundleId)
        }

        let sql = """
            SELECT \(clipSelectColumns)
            FROM clip_items c
            \(joins.joined(separator: " "))
            WHERE \(clauses.joined(separator: " AND "))
            ORDER BY CASE WHEN COALESCE(c.custom_title, '') LIKE ? ESCAPE '\\' THEN 0 ELSE 1 END, c.last_used_at DESC
            LIMIT ? OFFSET ?;
        """
        let stmt = try prepareUnlocked(sql)
        defer { sqlite3_finalize(stmt) }
        for (idx, val) in params.enumerated() {
            bindText(stmt, index: Int32(idx + 1), value: val)
        }
        bindText(stmt, index: Int32(params.count + 1), value: likePattern)
        sqlite3_bind_int(stmt, Int32(params.count + 2), Int32(limit))
        sqlite3_bind_int(stmt, Int32(params.count + 3), Int32(offset))

        var results: [ClipItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(readClipItem(stmt))
        }
        return results
    }

    public func updateCustomTitle(itemId: String, title: String?) throws {
        try queue.sync {
            try withTransactionUnlocked {
                let normalized = title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let finalTitle = (normalized?.isEmpty == true) ? nil : normalized
                let stmt = try prepareUnlocked("UPDATE clip_items SET custom_title = ?, updated_at = ? WHERE id = ?;")
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: finalTitle)
                sqlite3_bind_int64(stmt, 2, Date.nowMillis)
                bindText(stmt, index: 3, value: itemId)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw DatabaseError.stepFailed(lastErrorMessage())
                }
                if let updated = try fetchClipItemUnlocked(id: itemId) {
                    try refreshFTSUnlocked(for: updated)
                }
            }
        }
    }

    public func updatePlainText(itemId: String, newText: String) throws {
        try queue.sync {
            try withTransactionUnlocked {
                var newHash = BlobStorage.sha256Hex("text:\(newText)")
                // Avoid UNIQUE constraint violation if another item already has the same hash
                let checkStmt = try prepareUnlocked("SELECT id FROM clip_items WHERE content_hash = ? AND id != ? LIMIT 1;")
                defer { sqlite3_finalize(checkStmt) }
                bindText(checkStmt, index: 1, value: newHash)
                bindText(checkStmt, index: 2, value: itemId)
                if sqlite3_step(checkStmt) == SQLITE_ROW {
                    newHash = BlobStorage.sha256Hex("text:\(newText):\(itemId)")
                }

                let stmt = try prepareUnlocked("""
                    UPDATE clip_items
                    SET plain_text = ?, content_hash = ?, updated_at = ?
                    WHERE id = ?;
                """)
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: newText)
                bindText(stmt, index: 2, value: newHash)
                sqlite3_bind_int64(stmt, 3, Date.nowMillis)
                bindText(stmt, index: 4, value: itemId)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw DatabaseError.stepFailed(lastErrorMessage())
                }
                if let updated = try fetchClipItemUnlocked(id: itemId) {
                    try refreshFTSUnlocked(for: updated)
                }
            }
        }
    }

    public func updateLinkMetadata(
        itemId: String,
        title: String?,
        description: String?,
        faviconBlobId: String?,
        thumbBlobId: String?
    ) throws {
        try queue.sync {
            try withTransactionUnlocked {
                let stmt = try prepareUnlocked("""
                    UPDATE clip_items
                    SET link_title = COALESCE(?, link_title),
                        link_desc = COALESCE(?, link_desc),
                        link_favicon_blob_id = COALESCE(?, link_favicon_blob_id),
                        thumb_blob_id = COALESCE(?, thumb_blob_id),
                        updated_at = ?
                    WHERE id = ?;
                """)
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: title)
                bindText(stmt, index: 2, value: description)
                bindText(stmt, index: 3, value: faviconBlobId)
                bindText(stmt, index: 4, value: thumbBlobId)
                sqlite3_bind_int64(stmt, 5, Date.nowMillis)
                bindText(stmt, index: 6, value: itemId)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw DatabaseError.stepFailed(lastErrorMessage())
                }
                if let updated = try fetchClipItemUnlocked(id: itemId) {
                    try refreshFTSUnlocked(for: updated)
                }
            }
        }
    }

    public func touchLastUsed(itemId: String) throws {
        try queue.sync {
            let now = Date.nowMillis
            let stmt = try prepareUnlocked("UPDATE clip_items SET last_used_at = ?, updated_at = ? WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, now)
            sqlite3_bind_int64(stmt, 2, now)
            bindText(stmt, index: 3, value: itemId)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    // MARK: - Independent Reference Semantics & Deletion

    public func removeFromHistory(itemIds: [String]) throws {
        guard !itemIds.isEmpty else { return }
        try queue.sync {
            try withTransactionUnlocked {
                let stmt = try prepareUnlocked("UPDATE clip_items SET in_history = 0, updated_at = ? WHERE id = ?;")
                defer { sqlite3_finalize(stmt) }
                let now = Date.nowMillis
                for id in itemIds {
                    sqlite3_reset(stmt)
                    sqlite3_bind_int64(stmt, 1, now)
                    bindText(stmt, index: 2, value: id)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(lastErrorMessage())
                    }
                }
                try purgeUnreferencedClipItemsUnlocked()
            }
        }
    }

    public func clearHistory() throws {
        try queue.sync {
            try withTransactionUnlocked {
                try execUnlocked("UPDATE clip_items SET in_history = 0;")
                try purgeUnreferencedClipItemsUnlocked()
            }
        }
    }

    @discardableResult
    public func deleteExpiredHistory(
        olderThanTimestampMs cutoffMs: Int64,
        protectedItemIds: Set<String> = []
    ) throws -> Int {
        try queue.sync {
            try withTransactionUnlocked {
                let protectedList = Array(protectedItemIds)
                let exclusionClause: String
                if protectedList.isEmpty {
                    exclusionClause = ""
                } else {
                    let placeholders = Array(repeating: "?", count: protectedList.count).joined(separator: ", ")
                    exclusionClause = " AND id NOT IN (\(placeholders))"
                }
                let stmt = try prepareUnlocked(
                    "UPDATE clip_items SET in_history = 0 WHERE in_history = 1 AND last_used_at < ?\(exclusionClause);"
                )
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, cutoffMs)
                for (idx, id) in protectedList.enumerated() {
                    bindText(stmt, index: Int32(idx + 2), value: id)
                }
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw DatabaseError.stepFailed(lastErrorMessage())
                }
                let affected = Int(sqlite3_changes(db))
                try purgeUnreferencedClipItemsUnlocked()
                return affected
            }
        }
    }

    private func purgeUnreferencedClipItemsUnlocked() throws {
        try execUnlocked("""
            DELETE FROM clip_fts
            WHERE clip_id IN (
                SELECT id FROM clip_items
                WHERE in_history = 0
                  AND id NOT IN (SELECT DISTINCT clip_item_id FROM pinboard_items)
            );
            DELETE FROM clip_items
            WHERE in_history = 0
              AND id NOT IN (SELECT DISTINCT clip_item_id FROM pinboard_items);
        """)
    }

    // MARK: - Pinboards CRUD

    public func fetchPinboards() throws -> [Pinboard] {
        try queue.sync {
            let stmt = try prepareUnlocked("""
                SELECT id, name, color_token, sort_order, created_at, updated_at
                FROM pinboards
                ORDER BY sort_order ASC, created_at ASC;
            """)
            defer { sqlite3_finalize(stmt) }
            var results: [Pinboard] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                results.append(Pinboard(
                    id: columnString(stmt, index: 0) ?? "",
                    name: columnString(stmt, index: 1) ?? "",
                    colorToken: PinboardColorToken(rawValue: columnString(stmt, index: 2) ?? "blue") ?? .blue,
                    sortOrder: Int(sqlite3_column_int(stmt, 3)),
                    createdAt: sqlite3_column_int64(stmt, 4),
                    updatedAt: sqlite3_column_int64(stmt, 5)
                ))
            }
            return results
        }
    }

    @discardableResult
    public func createPinboard(name: String, colorToken: PinboardColorToken) throws -> Pinboard {
        try queue.sync {
            let maxOrderStmt = try prepareUnlocked("SELECT COALESCE(MAX(sort_order), -1) FROM pinboards;")
            defer { sqlite3_finalize(maxOrderStmt) }
            var nextOrder = 0
            if sqlite3_step(maxOrderStmt) == SQLITE_ROW {
                nextOrder = Int(sqlite3_column_int(maxOrderStmt, 0)) + 1
            }

            let pb = Pinboard(name: name, colorToken: colorToken, sortOrder: nextOrder)
            let stmt = try prepareUnlocked("""
                INSERT INTO pinboards (id, name, color_token, sort_order, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: pb.id)
            bindText(stmt, index: 2, value: pb.name)
            bindText(stmt, index: 3, value: pb.colorToken.rawValue)
            sqlite3_bind_int(stmt, 4, Int32(pb.sortOrder))
            sqlite3_bind_int64(stmt, 5, pb.createdAt)
            sqlite3_bind_int64(stmt, 6, pb.updatedAt)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
            return pb
        }
    }

    public func updatePinboard(_ pinboard: Pinboard) throws {
        try queue.sync {
            let stmt = try prepareUnlocked("""
                UPDATE pinboards SET name = ?, color_token = ?, sort_order = ?, updated_at = ?
                WHERE id = ?;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: pinboard.name)
            bindText(stmt, index: 2, value: pinboard.colorToken.rawValue)
            sqlite3_bind_int(stmt, 3, Int32(pinboard.sortOrder))
            sqlite3_bind_int64(stmt, 4, Date.nowMillis)
            bindText(stmt, index: 5, value: pinboard.id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func deletePinboard(id: String) throws {
        try queue.sync {
            try withTransactionUnlocked {
                let stmt = try prepareUnlocked("DELETE FROM pinboards WHERE id = ?;")
                defer { sqlite3_finalize(stmt) }
                bindText(stmt, index: 1, value: id)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw DatabaseError.stepFailed(lastErrorMessage())
                }
                try purgeUnreferencedClipItemsUnlocked()
            }
        }
    }

    public func reorderPinboards(orderedIds: [String]) throws {
        try queue.sync {
            try withTransactionUnlocked {
                let stmt = try prepareUnlocked("UPDATE pinboards SET sort_order = ?, updated_at = ? WHERE id = ?;")
                defer { sqlite3_finalize(stmt) }
                let now = Date.nowMillis
                for (idx, id) in orderedIds.enumerated() {
                    sqlite3_reset(stmt)
                    sqlite3_bind_int(stmt, 1, Int32(idx))
                    sqlite3_bind_int64(stmt, 2, now)
                    bindText(stmt, index: 3, value: id)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(lastErrorMessage())
                    }
                }
            }
        }
    }

    public func pinItems(itemIds: [String], toPinboard pinboardId: String) throws {
        guard !itemIds.isEmpty else { return }
        try queue.sync {
            try withTransactionUnlocked {
                let maxStmt = try prepareUnlocked("SELECT COALESCE(MAX(sort_order), -1) FROM pinboard_items WHERE pinboard_id = ?;")
                defer { sqlite3_finalize(maxStmt) }
                bindText(maxStmt, index: 1, value: pinboardId)
                var nextOrder = 0
                if sqlite3_step(maxStmt) == SQLITE_ROW {
                    nextOrder = Int(sqlite3_column_int(maxStmt, 0)) + 1
                }

                let stmt = try prepareUnlocked("""
                    INSERT OR IGNORE INTO pinboard_items (pinboard_id, clip_item_id, sort_order, pinned_at)
                    VALUES (?, ?, ?, ?);
                """)
                defer { sqlite3_finalize(stmt) }
                let now = Date.nowMillis
                for itemId in itemIds {
                    sqlite3_reset(stmt)
                    bindText(stmt, index: 1, value: pinboardId)
                    bindText(stmt, index: 2, value: itemId)
                    sqlite3_bind_int(stmt, 3, Int32(nextOrder))
                    sqlite3_bind_int64(stmt, 4, now)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(lastErrorMessage())
                    }
                    nextOrder += 1
                }
            }
        }
    }

    public func unpinItems(itemIds: [String], fromPinboard pinboardId: String) throws {
        guard !itemIds.isEmpty else { return }
        try queue.sync {
            try withTransactionUnlocked {
                let stmt = try prepareUnlocked("DELETE FROM pinboard_items WHERE pinboard_id = ? AND clip_item_id = ?;")
                defer { sqlite3_finalize(stmt) }
                for itemId in itemIds {
                    sqlite3_reset(stmt)
                    bindText(stmt, index: 1, value: pinboardId)
                    bindText(stmt, index: 2, value: itemId)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(lastErrorMessage())
                    }
                }
                try purgeUnreferencedClipItemsUnlocked()
            }
        }
    }

    public func moveItems(itemIds: [String], fromPinboard: String, toPinboard: String) throws {
        guard fromPinboard != toPinboard, !itemIds.isEmpty else { return }
        try queue.sync {
            try withTransactionUnlocked {
                let now = Date.nowMillis
                let insertStmt = try prepareUnlocked("""
                    INSERT OR IGNORE INTO pinboard_items (pinboard_id, clip_item_id, sort_order, pinned_at)
                    VALUES (?, ?, (SELECT COALESCE(MAX(sort_order), -1) + 1 FROM pinboard_items WHERE pinboard_id = ?), ?);
                """)
                defer { sqlite3_finalize(insertStmt) }
                for itemId in itemIds {
                    sqlite3_reset(insertStmt)
                    bindText(insertStmt, index: 1, value: toPinboard)
                    bindText(insertStmt, index: 2, value: itemId)
                    bindText(insertStmt, index: 3, value: toPinboard)
                    sqlite3_bind_int64(insertStmt, 4, now)
                    guard sqlite3_step(insertStmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(lastErrorMessage())
                    }
                }

                let deleteStmt = try prepareUnlocked("""
                    DELETE FROM pinboard_items WHERE pinboard_id = ? AND clip_item_id = ?;
                """)
                defer { sqlite3_finalize(deleteStmt) }
                for itemId in itemIds {
                    sqlite3_reset(deleteStmt)
                    bindText(deleteStmt, index: 1, value: fromPinboard)
                    bindText(deleteStmt, index: 2, value: itemId)
                    guard sqlite3_step(deleteStmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(lastErrorMessage())
                    }
                }
                try purgeUnreferencedClipItemsUnlocked()
            }
        }
    }

    public func reorderPinboardItems(pinboardId: String, orderedItemIds: [String]) throws {
        try queue.sync {
            try withTransactionUnlocked {
                let stmt = try prepareUnlocked("""
                    UPDATE pinboard_items SET sort_order = ?
                    WHERE pinboard_id = ? AND clip_item_id = ?;
                """)
                defer { sqlite3_finalize(stmt) }
                for (idx, itemId) in orderedItemIds.enumerated() {
                    sqlite3_reset(stmt)
                    sqlite3_bind_int(stmt, 1, Int32(idx))
                    bindText(stmt, index: 2, value: pinboardId)
                    bindText(stmt, index: 3, value: itemId)
                    guard sqlite3_step(stmt) == SQLITE_DONE else {
                        throw DatabaseError.stepFailed(lastErrorMessage())
                    }
                }
            }
        }
    }

    public func fetchDistinctSourceApps() throws -> [SourceAppInfo] {
        try queue.sync {
            let stmt = try prepareUnlocked("""
                SELECT source_bundle_id, COALESCE(MAX(source_app_name), source_bundle_id)
                FROM clip_items
                WHERE source_bundle_id IS NOT NULL AND source_bundle_id != ''
                GROUP BY source_bundle_id
                ORDER BY MAX(last_used_at) DESC, COALESCE(MAX(source_app_name), source_bundle_id) ASC
                LIMIT 50;
            """)
            defer { sqlite3_finalize(stmt) }
            var results: [SourceAppInfo] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let bundle = columnString(stmt, index: 0),
                   let name = columnString(stmt, index: 1) {
                    results.append(SourceAppInfo(bundleId: bundle, appName: name))
                }
            }
            return results
        }
    }

    // MARK: - Blobs & Garbage Collection

    public func insertBlobIfNeeded(_ blob: BlobRecord) throws {
        try queue.sync {
            let stmt = try prepareUnlocked("""
                INSERT OR IGNORE INTO blobs (id, relative_path, byte_size, mime_type, created_at)
                VALUES (?, ?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: blob.id)
            bindText(stmt, index: 2, value: blob.relativePath)
            sqlite3_bind_int64(stmt, 3, blob.byteSize)
            bindText(stmt, index: 4, value: blob.mimeType)
            sqlite3_bind_int64(stmt, 5, blob.createdAt)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func fetchBlob(id: String) throws -> BlobRecord? {
        try queue.sync {
            let stmt = try prepareUnlocked("""
                SELECT id, relative_path, byte_size, mime_type, created_at
                FROM blobs WHERE id = ? LIMIT 1;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return BlobRecord(
                    id: columnString(stmt, index: 0) ?? "",
                    relativePath: columnString(stmt, index: 1) ?? "",
                    byteSize: sqlite3_column_int64(stmt, 2),
                    mimeType: columnString(stmt, index: 3) ?? "application/octet-stream",
                    createdAt: sqlite3_column_int64(stmt, 4)
                )
            }
            return nil
        }
    }

    @discardableResult
    public func collectGarbageBlobs(blobStorage: BlobStorage, minAgeMs: Int64 = 0) throws -> Int {
        let cutoffMs = minAgeMs > 0 ? (Date.nowMillis - minAgeMs) : Int64.max
        let orphans: [BlobRecord] = try queue.sync {
            try withTransactionUnlocked {
                let query = """
                    SELECT b.id, b.relative_path, b.byte_size, b.mime_type, b.created_at
                    FROM blobs b
                    WHERE b.created_at <= ?
                      AND b.id NOT IN (
                        SELECT rtf_blob_id FROM clip_items WHERE rtf_blob_id IS NOT NULL
                        UNION
                        SELECT image_blob_id FROM clip_items WHERE image_blob_id IS NOT NULL
                        UNION
                        SELECT thumb_blob_id FROM clip_items WHERE thumb_blob_id IS NOT NULL
                        UNION
                        SELECT link_favicon_blob_id FROM clip_items WHERE link_favicon_blob_id IS NOT NULL
                        UNION
                        SELECT blob_id FROM note_attachments WHERE blob_id IS NOT NULL
                    );
                """
                let stmt = try prepareUnlocked(query)
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, cutoffMs)
                var orphanList: [BlobRecord] = []
                while sqlite3_step(stmt) == SQLITE_ROW {
                    orphanList.append(BlobRecord(
                        id: columnString(stmt, index: 0) ?? "",
                        relativePath: columnString(stmt, index: 1) ?? "",
                        byteSize: sqlite3_column_int64(stmt, 2),
                        mimeType: columnString(stmt, index: 3) ?? "",
                        createdAt: sqlite3_column_int64(stmt, 4)
                    ))
                }

                let delStmt = try prepareUnlocked("DELETE FROM blobs WHERE id = ?;")
                defer { sqlite3_finalize(delStmt) }
                var deletedOrphans: [BlobRecord] = []
                for blob in orphanList {
                    sqlite3_reset(delStmt)
                    bindText(delStmt, index: 1, value: blob.id)
                    if sqlite3_step(delStmt) == SQLITE_DONE {
                        deletedOrphans.append(blob)
                    }
                }
                return deletedOrphans
            }
        }

        for blob in orphans {
            blobStorage.deleteFile(relativePath: blob.relativePath)
        }
        return orphans.count
    }

    // MARK: - Sticky Notes CRUD

    public func fetchStickyNotes(includeArchived: Bool = false) throws -> [StickyNote] {
        try queue.sync {
            let whereClause = includeArchived ? "" : "WHERE is_archived = 0"
            let stmt = try prepareUnlocked("""
                SELECT id, title, markdown_content, theme_color,
                       frame_x, frame_y, frame_width, frame_height,
                       opacity, font_size, is_always_on_top, is_all_spaces,
                       is_collapsed, is_visible, is_archived, created_at, updated_at
                FROM sticky_notes
                \(whereClause)
                ORDER BY updated_at DESC;
            """)
            defer { sqlite3_finalize(stmt) }
            var notes: [StickyNote] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                notes.append(StickyNote(
                    id: columnString(stmt, index: 0) ?? "",
                    title: columnString(stmt, index: 1) ?? "",
                    markdownContent: columnString(stmt, index: 2) ?? "",
                    themeColor: StickyNoteTheme(rawValue: columnString(stmt, index: 3) ?? "yellow") ?? .yellow,
                    frameX: sqlite3_column_double(stmt, 4),
                    frameY: sqlite3_column_double(stmt, 5),
                    frameWidth: sqlite3_column_double(stmt, 6),
                    frameHeight: sqlite3_column_double(stmt, 7),
                    opacity: sqlite3_column_double(stmt, 8),
                    fontSize: sqlite3_column_double(stmt, 9),
                    isAlwaysOnTop: sqlite3_column_int(stmt, 10) != 0,
                    isAllSpaces: sqlite3_column_int(stmt, 11) != 0,
                    isCollapsed: sqlite3_column_int(stmt, 12) != 0,
                    isVisible: sqlite3_column_int(stmt, 13) != 0,
                    isArchived: sqlite3_column_int(stmt, 14) != 0,
                    createdAt: sqlite3_column_int64(stmt, 15),
                    updatedAt: sqlite3_column_int64(stmt, 16)
                ))
            }
            return notes
        }
    }

    public func saveStickyNote(_ note: StickyNote) throws {
        try queue.sync {
            let stmt = try prepareUnlocked("""
                INSERT INTO sticky_notes (
                    id, title, markdown_content, theme_color,
                    frame_x, frame_y, frame_width, frame_height,
                    opacity, font_size, is_always_on_top, is_all_spaces,
                    is_collapsed, is_visible, is_archived, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    markdown_content = excluded.markdown_content,
                    theme_color = excluded.theme_color,
                    frame_x = excluded.frame_x,
                    frame_y = excluded.frame_y,
                    frame_width = excluded.frame_width,
                    frame_height = excluded.frame_height,
                    opacity = excluded.opacity,
                    font_size = excluded.font_size,
                    is_always_on_top = excluded.is_always_on_top,
                    is_all_spaces = excluded.is_all_spaces,
                    is_collapsed = excluded.is_collapsed,
                    is_visible = excluded.is_visible,
                    is_archived = excluded.is_archived,
                    updated_at = excluded.updated_at;
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: note.id)
            bindText(stmt, index: 2, value: note.title)
            bindText(stmt, index: 3, value: note.markdownContent)
            bindText(stmt, index: 4, value: note.themeColor.rawValue)
            sqlite3_bind_double(stmt, 5, note.frameX)
            sqlite3_bind_double(stmt, 6, note.frameY)
            sqlite3_bind_double(stmt, 7, note.frameWidth)
            sqlite3_bind_double(stmt, 8, note.frameHeight)
            sqlite3_bind_double(stmt, 9, note.opacity)
            sqlite3_bind_double(stmt, 10, note.fontSize)
            sqlite3_bind_int(stmt, 11, note.isAlwaysOnTop ? 1 : 0)
            sqlite3_bind_int(stmt, 12, note.isAllSpaces ? 1 : 0)
            sqlite3_bind_int(stmt, 13, note.isCollapsed ? 1 : 0)
            sqlite3_bind_int(stmt, 14, note.isVisible ? 1 : 0)
            sqlite3_bind_int(stmt, 15, note.isArchived ? 1 : 0)
            sqlite3_bind_int64(stmt, 16, note.createdAt)
            sqlite3_bind_int64(stmt, 17, Date.nowMillis)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func deleteStickyNote(id: String) throws {
        try queue.sync {
            let stmt = try prepareUnlocked("DELETE FROM sticky_notes WHERE id = ?;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func addNoteAttachment(_ attachment: NoteAttachment) throws {
        try queue.sync {
            let stmt = try prepareUnlocked("""
                INSERT OR REPLACE INTO note_attachments (id, note_id, blob_id, filename)
                VALUES (?, ?, ?, ?);
            """)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: attachment.id)
            bindText(stmt, index: 2, value: attachment.noteId)
            bindText(stmt, index: 3, value: attachment.blobId)
            bindText(stmt, index: 4, value: attachment.filename)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw DatabaseError.stepFailed(lastErrorMessage())
            }
        }
    }

    public func fetchNoteAttachments(noteId: String) throws -> [NoteAttachment] {
        try queue.sync {
            let stmt = try prepareUnlocked("SELECT id, note_id, blob_id, filename FROM note_attachments WHERE note_id = ?;")
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, index: 1, value: noteId)
            var list: [NoteAttachment] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                list.append(NoteAttachment(
                    id: columnString(stmt, index: 0) ?? "",
                    noteId: columnString(stmt, index: 1) ?? "",
                    blobId: columnString(stmt, index: 2) ?? "",
                    filename: columnString(stmt, index: 3) ?? ""
                ))
            }
            return list
        }
    }
}
