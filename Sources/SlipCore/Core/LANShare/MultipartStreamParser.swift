import Foundation

public enum MultipartParserError: Error, Equatable, LocalizedError {
    case payloadTooLarge
    case malformedHeaders
    case ioError(String)
    case incompleteStream

    public var errorDescription: String? {
        switch self {
        case .payloadTooLarge: return "Uploaded payload exceeds the maximum allowed size."
        case .malformedHeaders: return "Malformed multipart headers."
        case .ioError(let msg): return "File write error: \(msg)"
        case .incompleteStream: return "Incomplete multipart stream."
        }
    }
}

public struct UploadedFilePart: Sendable {
    public let fieldName: String
    public let filename: String
    public let contentType: String
    public let tempFileURL: URL
    public let byteSize: Int64
}

public struct MultipartParseResult: Sendable {
    public let files: [UploadedFilePart]
    public let fields: [String: String]
}

/// Streaming multipart/form-data parser that writes file parts directly to disk
/// without buffering entire uploads in memory, handling arbitrary TCP chunk splits.
public final class MultipartStreamParser {
    private enum State {
        case preamble
        case partHeaders
        case partBody
        case finished
    }

    private let boundaryData: Data        // "--<boundary>"
    private let delimiterData: Data       // "\r\n--<boundary>"
    private let crlfData = Data("\r\n".utf8)
    private let headerEndData = Data("\r\n\r\n".utf8)
    private let maxUploadBytes: Int64
    private let tempDirectory: URL

    private var state: State = .preamble
    private var buffer = Data()
    private var totalReceivedBytes: Int64 = 0

    // Current part state
    private var currentFieldName: String = ""
    private var currentFilename: String?
    private var currentContentType: String = "application/octet-stream"
    private var currentTempURL: URL?
    private var currentFileHandle: FileHandle?
    private var currentPartBytes: Int64 = 0
    private var currentFieldData = Data()

    private var completedFiles: [UploadedFilePart] = []
    private var completedFields: [String: String] = [:]

    public init(
        boundary: String,
        maxUploadBytes: Int64,
        tempDirectory: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    ) {
        self.boundaryData = Data("--\(boundary)".utf8)
        self.delimiterData = Data("\r\n--\(boundary)".utf8)
        self.maxUploadBytes = maxUploadBytes
        self.tempDirectory = tempDirectory
    }

    public func feed(_ chunk: Data) throws {
        guard state != .finished else { return }
        totalReceivedBytes += Int64(chunk.count)
        if totalReceivedBytes > maxUploadBytes {
            cleanupTempFiles()
            throw MultipartParserError.payloadTooLarge
        }

        buffer.append(chunk)
        try processBuffer()
    }

    public func finish() throws -> MultipartParseResult {
        try processBuffer()
        guard state == .finished else {
            cleanupTempFiles()
            throw MultipartParserError.incompleteStream
        }
        return MultipartParseResult(files: completedFiles, fields: completedFields)
    }

    public func cleanupTempFiles() {
        try? currentFileHandle?.close()
        currentFileHandle = nil
        if let url = currentTempURL {
            try? FileManager.default.removeItem(at: url)
            currentTempURL = nil
        }
        for file in completedFiles {
            try? FileManager.default.removeItem(at: file.tempFileURL)
        }
        completedFiles.removeAll()
    }

    private func processBuffer() throws {
        while true {
            switch state {
            case .preamble:
                guard let range = buffer.range(of: boundaryData) else {
                    // Keep only trailing bytes that could be a partial boundary prefix
                    let keep = boundaryData.count
                    if buffer.count > keep {
                        buffer.removeSubrange(0..<(buffer.count - keep))
                    }
                    return
                }
                let afterBoundary = range.upperBound
                guard buffer.count >= afterBoundary + 2 else { return }
                let trailer = buffer.subdata(in: afterBoundary..<(afterBoundary + 2))
                if trailer == Data("--".utf8) {
                    buffer.removeAll()
                    state = .finished
                    return
                }
                if trailer == crlfData {
                    buffer.removeSubrange(0..<(afterBoundary + 2))
                    state = .partHeaders
                    continue
                }
                // Not a valid boundary line, skip past first byte
                buffer.removeSubrange(0..<(range.lowerBound + 1))

            case .partHeaders:
                guard let headerEndRange = buffer.range(of: headerEndData) else {
                    if buffer.count > 64 * 1024 {
                        cleanupTempFiles()
                        throw MultipartParserError.malformedHeaders
                    }
                    return
                }
                let headerBytes = buffer.subdata(in: 0..<headerEndRange.lowerBound)
                buffer.removeSubrange(0..<headerEndRange.upperBound)
                try parsePartHeaders(headerBytes)
                state = .partBody

            case .partBody:
                if let delimRange = buffer.range(of: delimiterData) {
                    let bodyPiece = buffer.subdata(in: 0..<delimRange.lowerBound)
                    try appendToCurrentPart(bodyPiece)
                    let afterDelim = delimRange.upperBound
                    // Need at least 2 bytes after delimiter ("--" or "\r\n")
                    if buffer.count < afterDelim + 2 {
                        // Write what we already extracted and keep delimiter in buffer
                        buffer.removeSubrange(0..<delimRange.lowerBound)
                        return
                    }
                    let trailer = buffer.subdata(in: afterDelim..<(afterDelim + 2))
                    try finalizeCurrentPart()

                    if trailer == Data("--".utf8) {
                        buffer.removeAll()
                        state = .finished
                        return
                    } else if trailer == crlfData {
                        buffer.removeSubrange(0..<(afterDelim + 2))
                        state = .partHeaders
                        continue
                    } else {
                        buffer.removeSubrange(0..<afterDelim)
                        state = .partHeaders
                        continue
                    }
                } else {
                    // Flush safe prefix to disk, retaining enough bytes in case delimiter is split across chunks
                    let safeLength = buffer.count - (delimiterData.count + 4)
                    if safeLength > 0 {
                        let safeData = buffer.subdata(in: 0..<safeLength)
                        try appendToCurrentPart(safeData)
                        buffer.removeSubrange(0..<safeLength)
                    }
                    return
                }

            case .finished:
                return
            }
        }
    }

    private func parsePartHeaders(_ data: Data) throws {
        guard let headerString = String(data: data, encoding: .utf8) else {
            throw MultipartParserError.malformedHeaders
        }
        currentFieldName = ""
        currentFilename = nil
        currentContentType = "application/octet-stream"
        currentPartBytes = 0
        currentFieldData.removeAll(keepingCapacity: true)

        for line in headerString.components(separatedBy: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-disposition:") {
                currentFieldName = extractHeaderParam(named: "name", in: line) ?? ""
                currentFilename = extractHeaderParam(named: "filename", in: line)
            } else if lower.hasPrefix("content-type:") {
                let value = line.dropFirst("content-type:".count).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { currentContentType = value }
            }
        }

        if let filename = currentFilename, !filename.isEmpty {
            let tempURL = tempDirectory.appendingPathComponent("\(UUID().uuidString).part")
            FileManager.default.createFile(atPath: tempURL.path, contents: nil)
            do {
                currentFileHandle = try FileHandle(forWritingTo: tempURL)
                currentTempURL = tempURL
            } catch {
                cleanupTempFiles()
                throw MultipartParserError.ioError(error.localizedDescription)
            }
        }
    }

    private func appendToCurrentPart(_ data: Data) throws {
        guard !data.isEmpty else { return }
        if let handle = currentFileHandle {
            do {
                try handle.write(contentsOf: data)
                currentPartBytes += Int64(data.count)
            } catch {
                cleanupTempFiles()
                throw MultipartParserError.ioError(error.localizedDescription)
            }
        } else {
            let maxFieldBytes = 1024 * 1024
            if currentFieldData.count + data.count > maxFieldBytes {
                cleanupTempFiles()
                throw MultipartParserError.payloadTooLarge
            }
            currentFieldData.append(data)
        }
    }

    private func finalizeCurrentPart() throws {
        if let handle = currentFileHandle, let tempURL = currentTempURL, let rawName = currentFilename {
            try? handle.close()
            currentFileHandle = nil
            currentTempURL = nil
            let sanitized = Self.sanitizeFilename(rawName)
            completedFiles.append(UploadedFilePart(
                fieldName: currentFieldName,
                filename: sanitized,
                contentType: currentContentType,
                tempFileURL: tempURL,
                byteSize: currentPartBytes
            ))
        } else if !currentFieldName.isEmpty {
            completedFields[currentFieldName] = String(data: currentFieldData, encoding: .utf8) ?? ""
        }
        currentFilename = nil
        currentFieldData.removeAll(keepingCapacity: true)
    }

    private func extractHeaderParam(named key: String, in line: String) -> String? {
        let pattern = #"\b\#(key)="([^"]*)""#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) else {
            return nil
        }
        return String(line[range])
    }

    public static func sanitizeFilename(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let base = (normalized as NSString).lastPathComponent
        var cleaned = base
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return "upload-\(Int(Date().timeIntervalSince1970))"
        }
        return cleaned
    }

    public static func moveUploadedFile(_ file: UploadedFilePart, toDirectory directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let baseName = (file.filename as NSString).deletingPathExtension
        let ext = (file.filename as NSString).pathExtension

        var candidate = directory.appendingPathComponent(file.filename)
        var counter = 1
        while fm.fileExists(atPath: candidate.path) {
            let suffixed = ext.isEmpty ? "\(baseName) (\(counter))" : "\(baseName) (\(counter)).\(ext)"
            candidate = directory.appendingPathComponent(suffixed)
            counter += 1
        }
        try fm.moveItem(at: file.tempFileURL, to: candidate)
        return candidate
    }
}
