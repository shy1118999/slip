import Foundation
import AppKit
import CryptoKit
import ImageIO

public final class BlobStorage: @unchecked Sendable {
    public let baseDirectory: URL
    private let standardizedBasePath: String
    private let fileManager = FileManager.default
    private let ioQueue = DispatchQueue(label: "com.slip.blobstorage.io")

    public init(baseDirectory: URL? = nil) {
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.baseDirectory = appSupport.appendingPathComponent("Slip/Blobs", isDirectory: true)
        }
        let stdPath = self.baseDirectory.standardizedFileURL.path
        self.standardizedBasePath = stdPath.hasSuffix("/") ? stdPath : stdPath + "/"
        try? fileManager.createDirectory(at: self.baseDirectory, withIntermediateDirectories: true)
        try? fileManager.createDirectory(
            at: self.baseDirectory.appendingPathComponent("Thumbs", isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    private static func sanitizeExtension(_ raw: String) -> String {
        let filtered = raw.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return String(String.UnicodeScalarView(filtered).prefix(16)).lowercased()
    }

    private static func sanitizeIdentifier(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let filtered = raw.unicodeScalars.filter { allowed.contains($0) }
        return String(String.UnicodeScalarView(filtered).prefix(128))
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ string: String) -> String {
        sha256Hex(Data(string.utf8))
    }

    @discardableResult
    public func saveBlob(data: Data, mimeType: String, fileExtension: String) throws -> BlobRecord {
        let hash = Self.sha256Hex(data)
        let prefix = String(hash.prefix(2))
        let ext = Self.sanitizeExtension(fileExtension)
        let filename = ext.isEmpty ? hash : "\(hash).\(ext)"
        let relativePath = "\(prefix)/\(filename)"
        guard let fullURL = safeFileURL(for: relativePath) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }

        try ioQueue.sync {
            if !fileManager.fileExists(atPath: fullURL.path) {
                try fileManager.createDirectory(at: fullURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: fullURL, options: .atomic)
            }
        }

        return BlobRecord(
            id: hash,
            relativePath: relativePath,
            byteSize: Int64(data.count),
            mimeType: mimeType
        )
    }

    public func saveThumbnail(for imageData: Data, sourceHash: String, maxDimension: CGFloat = 520) -> BlobRecord? {
        let safeHash = Self.sanitizeIdentifier(sourceHash)
        guard !safeHash.isEmpty else { return nil }
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let rep = NSBitmapImageRep(cgImage: cgThumb)
        guard let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else {
            return nil
        }

        let thumbId = "\(safeHash)_thumb"
        let prefix = String(safeHash.prefix(2))
        let relativePath = "Thumbs/\(prefix)/\(safeHash)_thumb.jpg"
        guard let fullURL = safeFileURL(for: relativePath) else { return nil }

        do {
            try ioQueue.sync {
                if !fileManager.fileExists(atPath: fullURL.path) {
                    try fileManager.createDirectory(at: fullURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try jpegData.write(to: fullURL, options: .atomic)
                }
            }
            return BlobRecord(
                id: thumbId,
                relativePath: relativePath,
                byteSize: Int64(jpegData.count),
                mimeType: "image/jpeg"
            )
        } catch {
            return nil
        }
    }

    public func safeFileURL(for relativePath: String) -> URL? {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.contains("\0") else {
            return nil
        }
        let candidate = baseDirectory.appendingPathComponent(relativePath).standardizedFileURL
        guard candidate.path.hasPrefix(standardizedBasePath) else {
            return nil
        }
        return candidate
    }

    public func fileURL(for relativePath: String) -> URL {
        safeFileURL(for: relativePath) ?? baseDirectory.appendingPathComponent("_invalid_")
    }

    public func readData(relativePath: String) -> Data? {
        guard let url = safeFileURL(for: relativePath) else { return nil }
        return try? Data(contentsOf: url)
    }

    public func deleteFile(relativePath: String) {
        guard let url = safeFileURL(for: relativePath) else { return }
        ioQueue.sync {
            try? fileManager.removeItem(at: url)
        }
    }

    public func totalDiskUsageBytes() -> Int64 {
        guard let enumerator = fileManager.enumerator(
            at: baseDirectory,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }
}
