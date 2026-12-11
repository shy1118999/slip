import Foundation
import SwiftUI

public enum ClipItemType: String, CaseIterable, Codable, Identifiable, Sendable {
    case text
    case rtf
    case link
    case image
    case file
    case color

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .text: return L10n.t("type.text")
        case .rtf: return L10n.t("type.rtf")
        case .link: return L10n.t("type.link")
        case .image: return L10n.t("type.image")
        case .file: return L10n.t("type.file")
        case .color: return L10n.t("type.color")
        }
    }

    public var symbolName: String {
        switch self {
        case .text: return "doc.text"
        case .rtf: return "doc.richtext"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "folder"
        case .color: return "paintpalette"
        }
    }

    public var accentColor: Color {
        switch self {
        case .text: return Color(hex: 0x5E5CE6)
        case .rtf: return Color(hex: 0xBF5AF2)
        case .link: return Color(hex: 0x0A84FF)
        case .image: return Color(hex: 0x30D158)
        case .file: return Color(hex: 0xFF9F0A)
        case .color: return Color(hex: 0xFF375F)
        }
    }
}

public struct ClipItemMetadata: Codable, Equatable, Hashable, Sendable {
    public var imageWidth: Int?
    public var imageHeight: Int?
    public var imageByteSize: Int64?
    public var filePaths: [String]?
    public var totalFileBytes: Int64?
    public var colorHex: String?
    public var colorR: Double?
    public var colorG: Double?
    public var colorB: Double?
    public var colorA: Double?
    public var isCode: Bool?
    public var isHTML: Bool?

    public init(
        imageWidth: Int? = nil,
        imageHeight: Int? = nil,
        imageByteSize: Int64? = nil,
        filePaths: [String]? = nil,
        totalFileBytes: Int64? = nil,
        colorHex: String? = nil,
        colorR: Double? = nil,
        colorG: Double? = nil,
        colorB: Double? = nil,
        colorA: Double? = nil,
        isCode: Bool? = nil,
        isHTML: Bool? = nil
    ) {
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.imageByteSize = imageByteSize
        self.filePaths = filePaths
        self.totalFileBytes = totalFileBytes
        self.colorHex = colorHex
        self.colorR = colorR
        self.colorG = colorG
        self.colorB = colorB
        self.colorA = colorA
        self.isCode = isCode
        self.isHTML = isHTML
    }

    public func encodedJSON() -> String? {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func decode(from json: String?) -> ClipItemMetadata? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ClipItemMetadata.self, from: data)
    }
}

public struct ClipItem: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var contentHash: String
    public var type: ClipItemType
    public var customTitle: String?
    public var plainText: String?
    public var rtfBlobId: String?
    public var imageBlobId: String?
    public var thumbBlobId: String?
    public var linkTitle: String?
    public var linkDesc: String?
    public var linkFaviconBlobId: String?
    public var metaJSON: String?
    public var sourceBundleId: String?
    public var sourceAppName: String?
    public var inHistory: Bool
    public var createdAt: Int64
    public var lastUsedAt: Int64
    public var updatedAt: Int64

    public init(
        id: String = UUID().uuidString,
        contentHash: String,
        type: ClipItemType,
        customTitle: String? = nil,
        plainText: String? = nil,
        rtfBlobId: String? = nil,
        imageBlobId: String? = nil,
        thumbBlobId: String? = nil,
        linkTitle: String? = nil,
        linkDesc: String? = nil,
        linkFaviconBlobId: String? = nil,
        metaJSON: String? = nil,
        sourceBundleId: String? = nil,
        sourceAppName: String? = nil,
        inHistory: Bool = true,
        createdAt: Int64 = Date.nowMillis,
        lastUsedAt: Int64 = Date.nowMillis,
        updatedAt: Int64 = Date.nowMillis
    ) {
        self.id = id
        self.contentHash = contentHash
        self.type = type
        self.customTitle = customTitle
        self.plainText = plainText
        self.rtfBlobId = rtfBlobId
        self.imageBlobId = imageBlobId
        self.thumbBlobId = thumbBlobId
        self.linkTitle = linkTitle
        self.linkDesc = linkDesc
        self.linkFaviconBlobId = linkFaviconBlobId
        self.metaJSON = metaJSON
        self.sourceBundleId = sourceBundleId
        self.sourceAppName = sourceAppName
        self.inHistory = inHistory
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.updatedAt = updatedAt
    }

    public var metadata: ClipItemMetadata? {
        ClipItemMetadata.decode(from: metaJSON)
    }

    public var displayTitle: String {
        if let custom = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        if type == .text, metadata?.isCode == true {
            return L10n.t("type.code")
        }
        return type.displayName
    }

    public var filePaths: [String] {
        if let paths = metadata?.filePaths, !paths.isEmpty {
            return paths
        }
        if type == .file, let text = plainText {
            return text.components(separatedBy: "\n").filter { !$0.isEmpty }
        }
        return []
    }

    public var footerText: String {
        switch type {
        case .text, .rtf:
            let count = plainText?.count ?? 0
            return "\(count) \(L10n.t("unit.chars"))"
        case .link:
            if let text = plainText, let url = URL(string: text), let host = url.host {
                return host
            }
            return L10n.t("type.link")
        case .image:
            let meta = metadata
            let dims = (meta?.imageWidth != nil && meta?.imageHeight != nil)
                ? "\(meta!.imageWidth!) × \(meta!.imageHeight!)"
                : L10n.t("type.image")
            if let bytes = meta?.imageByteSize {
                return "\(dims) • \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
            }
            return dims
        case .file:
            let paths = filePaths
            if paths.count == 1 {
                if let bytes = metadata?.totalFileBytes, bytes > 0 {
                    return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                }
                return L10n.t("unit.one_file")
            }
            return "\(paths.count) \(L10n.t("unit.files"))"
        case .color:
            return metadata?.colorHex ?? plainText ?? L10n.t("type.color")
        }
    }

    public var relativeTimeString: String {
        let now = Date.nowMillis
        let diffSec = max(0, (now - lastUsedAt) / 1000)
        if diffSec < 60 { return L10n.t("time.now") }
        if diffSec < 3600 { return "\(diffSec / 60)m" }
        if diffSec < 86400 { return "\(diffSec / 3600)h" }
        if diffSec < 86400 * 30 { return "\(diffSec / 86400)d" }
        return "\(diffSec / (86400 * 30))mo"
    }
}

public struct Pinboard: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var colorToken: PinboardColorToken
    public var sortOrder: Int
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: String = UUID().uuidString,
        name: String,
        colorToken: PinboardColorToken = .blue,
        sortOrder: Int = 0,
        createdAt: Int64 = Date.nowMillis,
        updatedAt: Int64 = Date.nowMillis
    ) {
        self.id = id
        self.name = name
        self.colorToken = colorToken
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct BlobRecord: Identifiable, Equatable, Codable, Sendable {
    public var id: String
    public var relativePath: String
    public var byteSize: Int64
    public var mimeType: String
    public var createdAt: Int64

    public init(
        id: String,
        relativePath: String,
        byteSize: Int64,
        mimeType: String,
        createdAt: Int64 = Date.nowMillis
    ) {
        self.id = id
        self.relativePath = relativePath
        self.byteSize = byteSize
        self.mimeType = mimeType
        self.createdAt = createdAt
    }
}

public struct StickyNote: Identifiable, Equatable, Codable, Sendable {
    public var id: String
    public var title: String
    public var markdownContent: String
    public var themeColor: StickyNoteTheme
    public var frameX: Double
    public var frameY: Double
    public var frameWidth: Double
    public var frameHeight: Double
    public var opacity: Double
    public var fontSize: Double
    public var isAlwaysOnTop: Bool
    public var isAllSpaces: Bool
    public var isCollapsed: Bool
    public var isVisible: Bool
    public var isArchived: Bool
    public var createdAt: Int64
    public var updatedAt: Int64

    public init(
        id: String = UUID().uuidString,
        title: String = "Untitled Note",
        markdownContent: String = "",
        themeColor: StickyNoteTheme = .yellow,
        frameX: Double = 160,
        frameY: Double = 240,
        frameWidth: Double = 320,
        frameHeight: Double = 300,
        opacity: Double = 0.96,
        fontSize: Double = 13.5,
        isAlwaysOnTop: Bool = false,
        isAllSpaces: Bool = false,
        isCollapsed: Bool = false,
        isVisible: Bool = true,
        isArchived: Bool = false,
        createdAt: Int64 = Date.nowMillis,
        updatedAt: Int64 = Date.nowMillis
    ) {
        self.id = id
        self.title = title
        self.markdownContent = markdownContent
        self.themeColor = themeColor
        self.frameX = frameX
        self.frameY = frameY
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.opacity = opacity
        self.fontSize = fontSize
        self.isAlwaysOnTop = isAlwaysOnTop
        self.isAllSpaces = isAllSpaces
        self.isCollapsed = isCollapsed
        self.isVisible = isVisible
        self.isArchived = isArchived
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var derivedTitle: String {
        let firstLine = markdownContent
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? ""
        let cleaned = firstLine.replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
        if !cleaned.isEmpty {
            return String(cleaned.prefix(48))
        }
        return title.isEmpty ? "Untitled Note" : title
    }
}

public struct NoteAttachment: Identifiable, Equatable, Codable, Sendable {
    public var id: String
    public var noteId: String
    public var blobId: String
    public var filename: String

    public init(
        id: String = UUID().uuidString,
        noteId: String,
        blobId: String,
        filename: String
    ) {
        self.id = id
        self.noteId = noteId
        self.blobId = blobId
        self.filename = filename
    }
}

public struct SourceAppInfo: Identifiable, Equatable, Hashable, Sendable {
    public var bundleId: String
    public var appName: String
    public var id: String { bundleId }

    public init(bundleId: String, appName: String) {
        self.bundleId = bundleId
        self.appName = appName
    }
}

public extension Date {
    static var nowMillis: Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }
}
