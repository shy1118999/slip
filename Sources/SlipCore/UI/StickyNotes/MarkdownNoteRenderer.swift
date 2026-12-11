import SwiftUI
import AppKit

private enum MarkdownBlock: Identifiable {
    case heading(id: Int, level: Int, text: String)
    case paragraph(id: Int, text: String)
    case taskItem(id: Int, checkboxIndex: Int, indent: Int, isChecked: Bool, text: String)
    case bulletItem(id: Int, indent: Int, text: String)
    case orderedItem(id: Int, indent: Int, number: String, text: String)
    case blockquote(id: Int, text: String)
    case codeBlock(id: Int, language: String, code: String)
    case horizontalRule(id: Int)
    case image(id: Int, alt: String, url: String)
    case table(id: Int, headers: [String], rows: [[String]])

    var id: Int {
        switch self {
        case .heading(let id, _, _),
             .paragraph(let id, _),
             .taskItem(let id, _, _, _, _),
             .bulletItem(let id, _, _),
             .orderedItem(let id, _, _, _),
             .blockquote(let id, _),
             .codeBlock(let id, _, _),
             .horizontalRule(let id),
             .image(let id, _, _),
             .table(let id, _, _):
            return id
        }
    }
}

public struct MarkdownNoteRenderer: View {
    public let markdown: String
    public let fontSize: Double
    public let database: DatabaseManager
    public let blobStorage: BlobStorage
    public let onToggleCheckbox: (Int) -> Void

    public init(
        markdown: String,
        fontSize: Double = 13.0,
        database: DatabaseManager,
        blobStorage: BlobStorage,
        onToggleCheckbox: @escaping (Int) -> Void
    ) {
        self.markdown = markdown
        self.fontSize = fontSize
        self.database = database
        self.blobStorage = blobStorage
        self.onToggleCheckbox = onToggleCheckbox
    }

    public var body: some View {
        let blocks = parseBlocks(markdown)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if blocks.isEmpty {
                    Text("Double-click or press ⌘E to edit...")
                        .font(.system(size: fontSize))
                        .foregroundColor(.secondary)
                        .italic()
                } else {
                    ForEach(blocks) { block in
                        renderBlock(block)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func renderBlock(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(_, let level, let text):
            let scale: CGFloat = level == 1 ? 1.45 : (level == 2 ? 1.25 : 1.1)
            inlineMarkdownText(text)
                .font(.system(size: CGFloat(fontSize) * scale, weight: .bold))
                .padding(.top, level == 1 ? 4 : 2)

        case .paragraph(_, let text):
            inlineMarkdownText(text)
                .font(.system(size: CGFloat(fontSize)))
                .fixedSize(horizontal: false, vertical: true)

        case .taskItem(_, let cbIndex, let indent, let isChecked, let text):
            HStack(alignment: .top, spacing: 6) {
                Button(action: { onToggleCheckbox(cbIndex) }) {
                    Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                        .foregroundColor(isChecked ? .accentColor : .secondary)
                        .font(.system(size: CGFloat(fontSize) + 1))
                }
                .buttonStyle(.plain)
                .padding(.top, 1)

                inlineMarkdownText(text)
                    .font(.system(size: CGFloat(fontSize)))
                    .strikethrough(isChecked)
                    .foregroundColor(isChecked ? .secondary : .primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent * 12))

        case .bulletItem(_, let indent, let text):
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .font(.system(size: CGFloat(fontSize), weight: .bold))
                    .foregroundColor(.secondary)
                inlineMarkdownText(text)
                    .font(.system(size: CGFloat(fontSize)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent * 12))

        case .orderedItem(_, let indent, let num, let text):
            HStack(alignment: .top, spacing: 6) {
                Text("\(num).")
                    .font(.system(size: CGFloat(fontSize), weight: .medium))
                    .foregroundColor(.secondary)
                inlineMarkdownText(text)
                    .font(.system(size: CGFloat(fontSize)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent * 12))

        case .blockquote(_, let text):
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.accentColor.opacity(0.6))
                    .frame(width: 3)
                inlineMarkdownText(text)
                    .font(.system(size: CGFloat(fontSize)))
                    .foregroundColor(.secondary)
                    .italic()
            }
            .padding(.vertical, 2)

        case .codeBlock(_, let language, let code):
            CodeBlockCardView(language: language, code: code, fontSize: max(11, fontSize - 1))

        case .horizontalRule:
            Divider().padding(.vertical, 4)

        case .image(_, let alt, let url):
            MarkdownInlineImageView(alt: alt, urlString: url, database: database, blobStorage: blobStorage)

        case .table(_, let headers, let rows):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(headers.enumerated()), id: \.offset) { _, h in
                        Text(h)
                            .font(.system(size: CGFloat(fontSize) - 1, weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(6)
                    }
                }
                .background(Color.primary.opacity(0.07))
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            inlineMarkdownText(cell)
                                .font(.system(size: CGFloat(fontSize) - 1))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                        }
                    }
                    Divider()
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private func inlineMarkdownText(_ raw: String) -> Text {
        if let attr = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attr)
        }
        return Text(raw)
    }

    private func parseBlocks(_ md: String) -> [MarkdownBlock] {
        let lines = md.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var i = 0
        var nextId = 0
        var checkboxCounter = 0

        let taskRegex = try! NSRegularExpression(pattern: #"^(\s*)[-*+]\s+\[([ xX])\]\s*(.*)$"#)
        let bulletRegex = try! NSRegularExpression(pattern: #"^(\s*)[-*+]\s+(.*)$"#)
        let orderedRegex = try! NSRegularExpression(pattern: #"^(\s*)(\d+)\.\s+(.*)$"#)
        let imageRegex = try! NSRegularExpression(pattern: #"^!\[([^\]]*)\]\(([^)]+)\)$"#)

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fencePrefix = trimmed.hasPrefix("```") ? "```" : "~~~"
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fencePrefix) {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(id: nextId, language: lang, code: codeLines.joined(separator: "\n")))
                nextId += 1
                continue
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                blocks.append(.horizontalRule(id: nextId))
                nextId += 1
                i += 1
                continue
            }

            // Heading
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }
                let level = min(6, hashes.count)
                let rest = trimmed.dropFirst(level)
                if rest.hasPrefix(" ") {
                    blocks.append(.heading(id: nextId, level: level, text: String(rest.dropFirst())))
                    nextId += 1
                    i += 1
                    continue
                }
            }

            // Image standalone line
            let nsTrimmed = trimmed as NSString
            if let imgMatch = imageRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: nsTrimmed.length)) {
                let alt = nsTrimmed.substring(with: imgMatch.range(at: 1))
                let url = nsTrimmed.substring(with: imgMatch.range(at: 2))
                blocks.append(.image(id: nextId, alt: alt, url: url))
                nextId += 1
                i += 1
                continue
            }

            // GFM Table
            if trimmed.contains("|"), i + 1 < lines.count,
               lines[i + 1].trimmingCharacters(in: .whitespaces).contains("---") {
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowTrim = lines[i].trimmingCharacters(in: .whitespaces)
                    if rowTrim.isEmpty || !rowTrim.contains("|") { break }
                    rows.append(splitTableRow(rowTrim))
                    i += 1
                }
                blocks.append(.table(id: nextId, headers: headers, rows: rows))
                nextId += 1
                continue
            }

            // Task list item
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            if let m = taskRegex.firstMatch(in: line, range: fullRange) {
                let indent = nsLine.substring(with: m.range(at: 1)).count / 2
                let state = nsLine.substring(with: m.range(at: 2))
                let text = nsLine.substring(with: m.range(at: 3))
                blocks.append(.taskItem(
                    id: nextId,
                    checkboxIndex: checkboxCounter,
                    indent: indent,
                    isChecked: state == "x" || state == "X",
                    text: text
                ))
                checkboxCounter += 1
                nextId += 1
                i += 1
                continue
            }

            // Unordered list item
            if let m = bulletRegex.firstMatch(in: line, range: fullRange) {
                let indent = nsLine.substring(with: m.range(at: 1)).count / 2
                let text = nsLine.substring(with: m.range(at: 2))
                blocks.append(.bulletItem(id: nextId, indent: indent, text: text))
                nextId += 1
                i += 1
                continue
            }

            // Ordered list item
            if let m = orderedRegex.firstMatch(in: line, range: fullRange) {
                let indent = nsLine.substring(with: m.range(at: 1)).count / 2
                let num = nsLine.substring(with: m.range(at: 2))
                let text = nsLine.substring(with: m.range(at: 3))
                blocks.append(.orderedItem(id: nextId, indent: indent, number: num, text: text))
                nextId += 1
                i += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix("> ") {
                blocks.append(.blockquote(id: nextId, text: String(trimmed.dropFirst(2))))
                nextId += 1
                i += 1
                continue
            }

            // Paragraph
            blocks.append(.paragraph(id: nextId, text: line))
            nextId += 1
            i += 1
        }
        return blocks
    }

    private func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

private struct CodeBlockCardView: View {
    let language: String
    let code: String
    let fontSize: Double
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(.secondary)
                Spacer()
                Button(action: {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                }) {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundColor(.accentColor)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.06))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: CGFloat(fontSize), design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
            }
        }
        .background(Color.black.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.1), lineWidth: 1))
    }
}

private struct MarkdownInlineImageView: View {
    let alt: String
    let urlString: String
    let database: DatabaseManager
    let blobStorage: BlobStorage

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 220)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "photo")
                    Text(alt.isEmpty ? "Image" : alt)
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(8)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .task(id: urlString) {
            if urlString.hasPrefix("slip-blob://") {
                let blobId = String(urlString.dropFirst("slip-blob://".count))
                if let blob = try? database.fetchBlob(id: blobId) {
                    image = await ThumbnailCache.shared.loadImage(
                        blobId: blob.id,
                        relativePath: blob.relativePath,
                        storage: blobStorage
                    )
                }
            }
        }
    }
}
