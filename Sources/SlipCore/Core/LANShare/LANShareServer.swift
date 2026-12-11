import Foundation
import Network
import Security
import Combine
import AppKit

public struct LANTransferEvent: Identifiable, Sendable {
    public let id = UUID()
    public let timestamp: Date
    public let direction: String // "Sent" or "Received"
    public let summary: String
}

public final class LANShareServer: ObservableObject {
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var port: UInt16 = 0
    @Published public private(set) var sessionToken: String = ""
    @Published public private(set) var availableInterfaces: [NetworkInterfaceInfo] = []
    @Published public var selectedInterface: NetworkInterfaceInfo?
    @Published public var allowUpload: Bool {
        didSet {
            let val = allowUpload
            serverQueue.async { self.serverAllowUpload = val }
        }
    }
    @Published public var passcodeEnabled: Bool = false {
        didSet {
            let val = passcodeEnabled
            serverQueue.async { self.serverPasscodeEnabled = val }
        }
    }
    @Published public private(set) var passcode: String = ""
    @Published public private(set) var events: [LANTransferEvent] = []
    @Published public private(set) var lastError: String?

    private let database: DatabaseManager
    private let blobStorage: BlobStorage
    private let pasteEngine: PasteEngine
    private let settings: SlipSettings

    private let serverQueue = DispatchQueue(label: "com.slip.lanshare.server", qos: .userInitiated)
    private var listener: NWListener?
    private var activePayload = LANSharedPayload()
    private var sharedFilePaths: [String] = []
    private var validAuthTokens: Set<String> = []
    private var serverAllowUpload: Bool = false
    private var serverPasscodeEnabled: Bool = false
    private var serverPasscode: String = ""
    private var serverPasscodeFailedAttempts: Int = 0
    private var serverPasscodeLockedUntil: Date?
    private var serverSessionToken: String = ""
    private var expiryTimer: DispatchSourceTimer?

    public init(
        database: DatabaseManager,
        blobStorage: BlobStorage,
        pasteEngine: PasteEngine,
        settings: SlipSettings = .shared
    ) {
        self.database = database
        self.blobStorage = blobStorage
        self.pasteEngine = pasteEngine
        self.settings = settings
        self.allowUpload = settings.lanAllowUploadByDefault
        self.serverAllowUpload = settings.lanAllowUploadByDefault
    }

    public var shareURLString: String? {
        guard isRunning, port > 0, let ip = selectedInterface?.ipAddress else { return nil }
        return "http://\(ip):\(port)/s/\(sessionToken)"
    }

    public func start(payload: LANSharedPayload = LANSharedPayload(), allowUpload: Bool? = nil) {
        stop()

        let newToken = Self.generateSecureToken(byteCount: 16)
        let newPasscode = String(format: "%04d", Int.random(in: 1000...9999))
        let effectiveAllowUpload = allowUpload ?? self.allowUpload

        let interfaces = NetworkInterfaceHelper.availableLANInterfaces()
        DispatchQueue.main.async {
            self.availableInterfaces = interfaces
            self.selectedInterface = interfaces.first
            self.lastError = interfaces.isEmpty ? "No active local network interface found." : nil
            self.allowUpload = effectiveAllowUpload
            self.sessionToken = newToken
            self.passcode = newPasscode
        }

        serverQueue.sync {
            self.activePayload = payload
            self.sharedFilePaths = payload.items.flatMap { $0.type == .file ? $0.filePaths : [] }
            self.serverSessionToken = newToken
            self.serverPasscode = newPasscode
            self.serverPasscodeFailedAttempts = 0
            self.serverPasscodeLockedUntil = nil
            self.serverAllowUpload = effectiveAllowUpload
            self.validAuthTokens.removeAll()
        }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: .any)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener else { return }
                guard self.listener === listener else { return }
                switch state {
                case .ready:
                    let boundPort = listener.port?.rawValue ?? 0
                    DispatchQueue.main.async {
                        self.port = boundPort
                        self.isRunning = true
                        self.scheduleAutoCloseIfNeeded()
                    }
                case .failed(let error):
                    DispatchQueue.main.async {
                        self.lastError = error.localizedDescription
                        self.isRunning = false
                    }
                case .cancelled:
                    DispatchQueue.main.async {
                        self.isRunning = false
                    }
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.handleNewConnection(connection)
            }

            serverQueue.sync {
                self.listener = listener
            }
            listener.start(queue: serverQueue)
        } catch {
            DispatchQueue.main.async {
                self.lastError = error.localizedDescription
                self.isRunning = false
            }
        }
    }

    public func stop() {
        serverQueue.async { [weak self] in
            guard let self else { return }
            self.expiryTimer?.cancel()
            self.expiryTimer = nil
            self.listener?.cancel()
            self.listener = nil
            self.validAuthTokens.removeAll()
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isRunning = false
            self.port = 0
        }
    }

    public func regeneratePasscode() {
        let newCode = String(format: "%04d", Int.random(in: 1000...9999))
        serverQueue.async { [weak self] in
            guard let self else { return }
            self.validAuthTokens.removeAll()
            self.serverPasscode = newCode
            self.serverPasscodeFailedAttempts = 0
            self.serverPasscodeLockedUntil = nil
        }
        DispatchQueue.main.async { [weak self] in
            self?.passcode = newCode
        }
    }

    private func scheduleAutoCloseIfNeeded() {
        expiryTimer?.cancel()
        expiryTimer = nil
        guard let timeout = settings.lanAutoClosePolicy.timeoutSeconds else { return }
        let timer = DispatchSource.makeTimerSource(queue: serverQueue)
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { [weak self] in
            self?.stop()
        }
        timer.resume()
        expiryTimer = timer
    }

    // MARK: - Connection & HTTP/1.1 Handling

    private func handleNewConnection(_ connection: NWConnection) {
        connection.start(queue: serverQueue)
        readHTTPHeaders(on: connection, accumulated: Data())
    }

    private func readHTTPHeaders(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if error != nil {
                connection.cancel()
                return
            }
            var buffer = accumulated
            if let data { buffer.append(data) }

            let headerEnd = Data("\r\n\r\n".utf8)
            if let range = buffer.range(of: headerEnd) {
                let headerData = buffer.subdata(in: 0..<range.lowerBound)
                let bodyRemainder = buffer.subdata(in: range.upperBound..<buffer.count)
                self.routeRequest(headerData: headerData, initialBody: bodyRemainder, connection: connection)
            } else if buffer.count > 64 * 1024 || isComplete {
                self.sendSimpleResponse(connection, status: "400 Bad Request", body: "Invalid request")
            } else {
                self.readHTTPHeaders(on: connection, accumulated: buffer)
            }
        }
    }

    private func routeRequest(headerData: Data, initialBody: Data, connection: NWConnection) {
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            sendSimpleResponse(connection, status: "400 Bad Request", body: "Invalid headers")
            return
        }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimpleResponse(connection, status: "400 Bad Request", body: "Missing request line")
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendSimpleResponse(connection, status: "400 Bad Request", body: "Malformed request line")
            return
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let components = URLComponents(string: rawTarget)
        let path = components?.path ?? rawTarget
        let queryItems = components?.queryItems ?? []

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        let expectedPrefix = "/s/\(serverSessionToken)"
        guard path == expectedPrefix || path.hasPrefix(expectedPrefix + "/") else {
            sendSimpleResponse(connection, status: "404 Not Found", body: "Not found")
            return
        }

        let subPath = String(path.dropFirst(expectedPrefix.count))

        // Main HTML page
        if method == "GET" && (subPath.isEmpty || subPath == "/") {
            let html = WebTemplates.renderPage(
                sessionToken: serverSessionToken,
                payload: activePayload,
                allowUpload: serverAllowUpload,
                requiresPasscode: serverPasscodeEnabled,
                maxUploadMB: settings.lanMaxUploadMB
            )
            sendResponse(connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))
            logEvent(direction: "Sent", summary: "Device opened share page")
            return
        }

        // Passcode auth endpoint
        if method == "POST" && subPath == "/auth" {
            if let lockedUntil = serverPasscodeLockedUntil, lockedUntil > Date() {
                sendSimpleResponse(connection, status: "429 Too Many Requests", body: "Too many failed attempts. Please try again later.")
                return
            }
            guard let contentLength = Int(headers["content-length"] ?? "0"), contentLength >= 0 else {
                sendSimpleResponse(connection, status: "400 Bad Request", body: "Invalid Content-Length")
                return
            }
            readSmallBody(connection: connection, initial: initialBody, expectedLength: min(contentLength, 4096)) { body in
                if let lockedUntil = self.serverPasscodeLockedUntil, lockedUntil > Date() {
                    self.sendSimpleResponse(connection, status: "429 Too Many Requests", body: "Too many failed attempts. Please try again later.")
                    return
                }
                guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let submitted = json["passcode"] as? String,
                      Self.constantTimeEquals(submitted, self.serverPasscode) else {
                    self.serverPasscodeFailedAttempts += 1
                    if self.serverPasscodeFailedAttempts >= 5 {
                        self.serverPasscodeLockedUntil = Date().addingTimeInterval(60)
                        self.serverPasscodeFailedAttempts = 0
                    }
                    self.sendSimpleResponse(connection, status: "403 Forbidden", body: "Invalid passcode")
                    return
                }
                self.serverPasscodeFailedAttempts = 0
                self.serverPasscodeLockedUntil = nil
                let authToken = Self.generateSecureToken(byteCount: 16)
                self.validAuthTokens.insert(authToken)
                let resp = "{\"authToken\":\"\(authToken)\"}"
                self.sendResponse(connection, status: "200 OK", contentType: "application/json", body: Data(resp.utf8))
            }
            return
        }

        // Check passcode authorization for all remaining endpoints
        if serverPasscodeEnabled {
            let headerAuth = headers["x-slip-auth"]
            let queryAuth = queryItems.first(where: { $0.name == "auth" })?.value
            let provided = headerAuth ?? queryAuth ?? ""
            guard validAuthTokens.contains(provided) else {
                sendSimpleResponse(connection, status: "401 Unauthorized", body: "Authentication required")
                return
            }
        }

        // Authenticated cards fragment (used after passcode unlock so content is never leaked in unauthenticated HTML)
        if method == "GET" && subPath == "/content" {
            let fragment = WebTemplates.renderCardsFragment(
                sessionToken: serverSessionToken,
                payload: activePayload,
                deferMediaSrc: serverPasscodeEnabled
            )
            sendResponse(connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(fragment.utf8))
            return
        }

        // Blob download
        if method == "GET" && subPath.hasPrefix("/blob/") {
            let blobId = String(subPath.dropFirst("/blob/".count))
            let isDownload = queryItems.first(where: { $0.name == "download" })?.value == "1"
            serveBlob(blobId: blobId, asDownload: isDownload, connection: connection)
            return
        }

        // Shared file download (validated strictly against allowlisted indices)
        if method == "GET" && subPath.hasPrefix("/file/") {
            let idxStr = String(subPath.dropFirst("/file/".count))
            guard let idx = Int(idxStr), sharedFilePaths.indices.contains(idx) else {
                sendSimpleResponse(connection, status: "404 Not Found", body: "File not found")
                return
            }
            let fileURL = URL(fileURLWithPath: sharedFilePaths[idx])
            let sent = streamFile(at: fileURL, mimeType: "application/octet-stream", filename: fileURL.lastPathComponent, asDownload: true, connection: connection)
            if sent {
                logEvent(direction: "Sent", summary: "Downloaded \(fileURL.lastPathComponent)")
            }
            return
        }

        // Upload text
        if method == "POST" && subPath == "/upload/text" {
            guard serverAllowUpload else {
                sendSimpleResponse(connection, status: "403 Forbidden", body: "Uploads disabled")
                return
            }
            guard let contentLength = Int(headers["content-length"] ?? "0"), contentLength >= 0 else {
                sendSimpleResponse(connection, status: "400 Bad Request", body: "Invalid Content-Length")
                return
            }
            if contentLength > 2 * 1024 * 1024 {
                sendSimpleResponse(connection, status: "413 Payload Too Large", body: "Text too large")
                return
            }
            readSmallBody(connection: connection, initial: initialBody, expectedLength: contentLength) { body in
                guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let text = json["text"] as? String,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    self.sendSimpleResponse(connection, status: "400 Bad Request", body: "Empty text")
                    return
                }
                let ua = headers["user-agent"] ?? "LAN Device"
                self.ingestReceivedText(text, userAgent: ua)
                self.sendResponse(connection, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
            }
            return
        }

        // Streaming file upload
        if method == "POST" && subPath == "/upload/file" {
            guard serverAllowUpload else {
                sendSimpleResponse(connection, status: "403 Forbidden", body: "Uploads disabled")
                return
            }
            guard let contentLength = Int64(headers["content-length"] ?? "0"), contentLength > 0 else {
                sendSimpleResponse(connection, status: "400 Bad Request", body: "Invalid Content-Length")
                return
            }
            let maxBytes = settings.lanMaxUploadBytes
            if contentLength > maxBytes {
                sendSimpleResponse(connection, status: "413 Payload Too Large", body: "Exceeds max upload limit")
                return
            }
            guard let contentType = headers["content-type"],
                  let boundary = extractBoundary(from: contentType) else {
                sendSimpleResponse(connection, status: "400 Bad Request", body: "Missing multipart boundary")
                return
            }
            let parser = MultipartStreamParser(boundary: boundary, maxUploadBytes: maxBytes)
            let ua = headers["user-agent"] ?? "LAN Device"
            streamMultipartUpload(
                connection: connection,
                parser: parser,
                initialBody: initialBody,
                expectedLength: contentLength,
                receivedSoFar: Int64(initialBody.count),
                userAgent: ua
            )
            return
        }

        sendSimpleResponse(connection, status: "404 Not Found", body: "Not found")
    }

    private func serveBlob(blobId: String, asDownload: Bool, connection: NWConnection) {
        // Ensure blobId belongs to the currently shared payload
        let allowedBlobIds: Set<String> = Set(activePayload.items.compactMap { $0.imageBlobId })
        guard allowedBlobIds.contains(blobId),
              let blob = try? database.fetchBlob(id: blobId) else {
            sendSimpleResponse(connection, status: "404 Not Found", body: "Blob not found")
            return
        }
        let url = blobStorage.fileURL(for: blob.relativePath)
        streamFile(at: url, mimeType: blob.mimeType, filename: url.lastPathComponent, asDownload: asDownload, connection: connection)
    }

    @discardableResult
    private func streamFile(at url: URL, mimeType: String, filename: String, asDownload: Bool, connection: NWConnection) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? Int64 else {
            sendSimpleResponse(connection, status: "404 Not Found", body: "File unavailable")
            return false
        }

        let safeMime = Self.sanitizeHeaderValue(mimeType, fallback: "application/octet-stream")
        var header = "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: \(safeMime)\r\n"
        header += "Content-Length: \(fileSize)\r\n"
        header += "X-Content-Type-Options: nosniff\r\n"
        if asDownload {
            let safeName = Self.sanitizeDispositionFilename(filename)
            header += "Content-Disposition: attachment; filename=\"\(safeName)\"\r\n"
        }
        header += "Connection: close\r\n\r\n"

        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.sendNextFileChunk(handle: handle, connection: connection)
        })
        return true
    }

    private func sendNextFileChunk(handle: FileHandle, connection: NWConnection) {
        let chunkSize = 65_536
        let chunk = (try? handle.read(upToCount: chunkSize)) ?? Data()
        if chunk.isEmpty {
            try? handle.close()
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.sendNextFileChunk(handle: handle, connection: connection)
        })
    }

    private func streamMultipartUpload(
        connection: NWConnection,
        parser: MultipartStreamParser,
        initialBody: Data,
        expectedLength: Int64,
        receivedSoFar: Int64,
        userAgent: String
    ) {
        do {
            if !initialBody.isEmpty {
                try parser.feed(initialBody)
            }
            if expectedLength > 0 && receivedSoFar >= expectedLength {
                let result = try parser.finish()
                handleUploadedFiles(result.files, userAgent: userAgent)
                sendResponse(connection, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
                return
            }
        } catch MultipartParserError.payloadTooLarge {
            sendSimpleResponse(connection, status: "413 Payload Too Large", body: "Payload too large")
            return
        } catch {
            parser.cleanupTempFiles()
            sendSimpleResponse(connection, status: "400 Bad Request", body: error.localizedDescription)
            return
        }

        receiveNextMultipartChunk(
            connection: connection,
            parser: parser,
            expectedLength: expectedLength,
            receivedSoFar: receivedSoFar,
            userAgent: userAgent
        )
    }

    private func receiveNextMultipartChunk(
        connection: NWConnection,
        parser: MultipartStreamParser,
        expectedLength: Int64,
        receivedSoFar: Int64,
        userAgent: String
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else {
                parser.cleanupTempFiles()
                connection.cancel()
                return
            }
            if error != nil {
                parser.cleanupTempFiles()
                connection.cancel()
                return
            }
            var total = receivedSoFar
            do {
                if let data, !data.isEmpty {
                    total += Int64(data.count)
                    try parser.feed(data)
                }
                if isComplete || (expectedLength > 0 && total >= expectedLength) {
                    let result = try parser.finish()
                    self.handleUploadedFiles(result.files, userAgent: userAgent)
                    self.sendResponse(connection, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
                } else {
                    self.receiveNextMultipartChunk(
                        connection: connection,
                        parser: parser,
                        expectedLength: expectedLength,
                        receivedSoFar: total,
                        userAgent: userAgent
                    )
                }
            } catch MultipartParserError.payloadTooLarge {
                self.sendSimpleResponse(connection, status: "413 Payload Too Large", body: "Payload too large")
            } catch {
                parser.cleanupTempFiles()
                self.sendSimpleResponse(connection, status: "400 Bad Request", body: error.localizedDescription)
            }
        }
    }

    private func handleUploadedFiles(_ files: [UploadedFilePart], userAgent: String) {
        guard !files.isEmpty else { return }
        let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let receiveDir = downloadsDir.appendingPathComponent("Slip", isDirectory: true)

        var movedURLs: [URL] = []
        for file in files {
            do {
                let finalURL = try MultipartStreamParser.moveUploadedFile(file, toDirectory: receiveDir)
                movedURLs.append(finalURL)
            } catch {
                try? FileManager.default.removeItem(at: file.tempFileURL)
            }
        }
        guard !movedURLs.isEmpty else { return }

        let sourceLabel = "LAN Transfer (\(shortDeviceLabel(from: userAgent)))"
        let snapshot = PasteboardSnapshot(fileURLs: movedURLs)
        if let parsed = PasteboardParser.parse(
            snapshot: snapshot,
            blobStorage: blobStorage,
            sourceBundleId: "com.slip.lanshare",
            sourceAppName: sourceLabel
        ) {
            for blob in parsed.blobs {
                try? database.insertBlobIfNeeded(blob)
            }
            _ = try? database.upsertClipItem(parsed.item)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .slipDatabaseDidChange, object: nil)
            }
        }

        let names = movedURLs.map { $0.lastPathComponent }.joined(separator: ", ")
        logEvent(direction: "Received", summary: "Saved \(names) to ~/Downloads/Slip")
    }

    private func ingestReceivedText(_ text: String, userAgent: String) {
        let sourceLabel = "LAN Transfer (\(shortDeviceLabel(from: userAgent)))"
        let snapshot = PasteboardSnapshot(plainText: text)
        if let parsed = PasteboardParser.parse(
            snapshot: snapshot,
            blobStorage: blobStorage,
            sourceBundleId: "com.slip.lanshare",
            sourceAppName: sourceLabel
        ) {
            if let res = try? database.upsertClipItem(parsed.item) {
                if settings.lanAutoCopyReceived {
                    DispatchQueue.main.async {
                        self.pasteEngine.writeItemToPasteboard(res.item, plainTextOnly: false)
                    }
                }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .slipDatabaseDidChange, object: nil)
                }
            }
        }
        let preview = String(text.prefix(40)).replacingOccurrences(of: "\n", with: " ")
        logEvent(direction: "Received", summary: "Text: \(preview)")
    }

    private func readSmallBody(
        connection: NWConnection,
        initial: Data,
        expectedLength: Int,
        completion: @escaping (Data) -> Void
    ) {
        guard expectedLength >= 0 else {
            sendSimpleResponse(connection, status: "400 Bad Request", body: "Invalid Content-Length")
            return
        }
        if initial.count >= expectedLength {
            completion(initial.prefix(expectedLength))
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { connection.cancel(); return }
            var combined = initial
            if let data { combined.append(data) }
            if combined.count >= expectedLength || isComplete {
                completion(combined.prefix(expectedLength))
            } else {
                self.readSmallBody(connection: connection, initial: combined, expectedLength: expectedLength, completion: completion)
            }
        }
    }

    private func sendSimpleResponse(_ connection: NWConnection, status: String, body: String) {
        sendResponse(connection, status: status, contentType: "text/plain; charset=utf-8", body: Data(body.utf8))
    }

    private func sendResponse(_ connection: NWConnection, status: String, contentType: String, body: Data) {
        let safeContentType = Self.sanitizeHeaderValue(contentType, fallback: "application/octet-stream")
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(safeContentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "X-Content-Type-Options: nosniff\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n\r\n"
        var full = Data(header.utf8)
        full.append(body)
        connection.send(content: full, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func sanitizeHeaderValue(_ raw: String, fallback: String) -> String {
        let cleaned = raw.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : cleaned
    }

    private static func sanitizeDispositionFilename(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "\r\n\0\"\\/")
        let cleaned = raw.components(separatedBy: forbidden).joined(separator: "_")
        return cleaned.isEmpty ? "download" : cleaned
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }

    private func extractBoundary(from contentType: String) -> String? {
        for part in contentType.components(separatedBy: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("boundary=") {
                return trimmed.dropFirst("boundary=".count)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            }
        }
        return nil
    }

    private func shortDeviceLabel(from ua: String) -> String {
        if ua.contains("iPhone") { return "iPhone" }
        if ua.contains("iPad") { return "iPad" }
        if ua.contains("Android") { return "Android" }
        if ua.contains("Macintosh") { return "Mac" }
        if ua.contains("Windows") { return "Windows" }
        return "Browser"
    }

    private func logEvent(direction: String, summary: String) {
        let event = LANTransferEvent(timestamp: Date(), direction: direction, summary: summary)
        DispatchQueue.main.async {
            self.events.insert(event, at: 0)
            if self.events.count > 50 {
                self.events.removeLast()
            }
        }
    }

    public static func generateSecureToken(byteCount: Int = 16) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    deinit {
        expiryTimer?.cancel()
        listener?.cancel()
    }
}
