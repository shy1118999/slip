import Foundation
import AppKit
import ImageIO

public final class ThumbnailCache: @unchecked Sendable {
    public static let shared = ThumbnailCache()

    private let cache: NSCache<NSString, NSImage>

    public init(maxCostBytes: Int = 40 * 1024 * 1024) {
        let c = NSCache<NSString, NSImage>()
        c.totalCostLimit = maxCostBytes
        c.countLimit = 300
        self.cache = c
    }

    public func cachedImage(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    public func store(_ image: NSImage, for key: String) {
        let cost = estimatedBytes(for: image)
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    public func loadImage(blobId: String, relativePath: String, storage: BlobStorage) async -> NSImage? {
        if let existing = cachedImage(for: blobId) {
            return existing
        }
        let image: NSImage? = await Task.detached(priority: .userInitiated) {
            guard let data = storage.readData(relativePath: relativePath) else {
                return nil
            }
            if let source = CGImageSourceCreateWithData(data as CFData, nil),
               let cgImage = CGImageSourceCreateImageAtIndex(
                   source,
                   0,
                   [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
               ) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
            return NSImage(data: data)
        }.value

        if let image {
            store(image, for: blobId)
        }
        return image
    }

    public func clearMemoryCache() {
        cache.removeAllObjects()
    }

    private func estimatedBytes(for image: NSImage) -> Int {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let (pixels, overflow1) = cgImage.width.multipliedReportingOverflow(by: cgImage.height)
            let (bytes, overflow2) = pixels.multipliedReportingOverflow(by: 4)
            if !overflow1 && !overflow2 {
                return max(1024, bytes)
            }
            return 40 * 1024 * 1024
        }
        let size = image.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return 1024
        }
        let raw = min(size.width * size.height * 4.0, Double(40 * 1024 * 1024))
        return max(1024, Int(raw))
    }
}
