import SwiftUI
import AppKit

public enum MarkdownFormatAction {
    case heading
    case bold
    case italic
    case todo
    case bullet
    case codeBlock
}

/// Bear/Typora-style live WYSIWYG Markdown editor built on native AppKit NSTextView.
/// Renders headings, bold, italic, strikethrough, inline code, fenced code blocks, blockquotes,
/// and clickable task checkboxes LIVE as you type — zero mode switching required.
public struct WYSIWYGMarkdownEditor: NSViewRepresentable {
    @Binding public var text: String
    public var fontSize: Double
    public var pendingAction: Binding<MarkdownFormatAction?>
    public var onPasteImage: (Data) -> String?

    public init(
        text: Binding<String>,
        fontSize: Double = 13.5,
        pendingAction: Binding<MarkdownFormatAction?>,
        onPasteImage: @escaping (Data) -> String?
    ) {
        self._text = text
        self.fontSize = fontSize
        self.pendingAction = pendingAction
        self.onPasteImage = onPasteImage
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false

        let textView = LiveMarkdownTextView()
        textView.delegate = context.coordinator
        textView.isRichText = true
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.baseFontSize = CGFloat(fontSize)
        textView.onPasteImage = onPasteImage
        textView.onTextMutated = { [weak coordinator = context.coordinator] newStr in
            coordinator?.syncFromTextView(newStr)
        }

        textView.autoresizingMask = [.width]
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true

        textView.string = text
        textView.applyLiveMarkdownStyling()

        scrollView.documentView = textView
        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? LiveMarkdownTextView else { return }
        context.coordinator.parent = self
        textView.onPasteImage = onPasteImage

        var needsRestyle = false
        if abs(textView.baseFontSize - CGFloat(fontSize)) > 0.1 {
            textView.baseFontSize = CGFloat(fontSize)
            needsRestyle = true
        }

        if textView.string != text && !context.coordinator.isUpdatingFromTextView {
            let sel = textView.selectedRange()
            textView.string = text
            let safeLoc = min(sel.location, (text as NSString).length)
            textView.setSelectedRange(NSRange(location: safeLoc, length: 0))
            needsRestyle = true
        }

        if needsRestyle {
            textView.applyLiveMarkdownStyling()
        }

        if let action = pendingAction.wrappedValue {
            DispatchQueue.main.async {
                self.pendingAction.wrappedValue = nil
                textView.applyFormatAction(action)
            }
        }
    }

    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: WYSIWYGMarkdownEditor
        var isUpdatingFromTextView = false

        init(_ parent: WYSIWYGMarkdownEditor) {
            self.parent = parent
        }

        func syncFromTextView(_ newStr: String) {
            isUpdatingFromTextView = true
            parent.text = newStr
            isUpdatingFromTextView = false
        }

        public func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? LiveMarkdownTextView else { return }
            if tv.hasMarkedText() { return }
            syncFromTextView(tv.string)
            tv.applyLiveMarkdownStyling()
        }
    }
}

final class LiveMarkdownTextView: NSTextView {
    var baseFontSize: CGFloat = 13.5
    var onPasteImage: ((Data) -> String?)?
    var onTextMutated: ((String) -> Void)?

    private static let headingRegex = try! NSRegularExpression(pattern: #"^(#{1,6})(\s+)(.*)$"#, options: [.anchorsMatchLines])
    private static let boldRegex = try! NSRegularExpression(pattern: #"(\*\*)([^*\n]+)(\*\*)"#)
    private static let italicRegex = try! NSRegularExpression(pattern: #"(?<!\*)(\*)([^*\n]+)(\*)(?!\*)"#)
    private static let strikeRegex = try! NSRegularExpression(pattern: #"(~~)([^~\n]+)(~~)"#)
    private static let inlineCodeRegex = try! NSRegularExpression(pattern: #"(`)([^`\n]+)(`)"#)
    private static let taskRegex = try! NSRegularExpression(pattern: #"^(\s*[-*+]\s+)(\[[ xX]\])(\s+)(.*)$"#, options: [.anchorsMatchLines])
    private static let quoteRegex = try! NSRegularExpression(pattern: #"^(>\s+)(.*)$"#, options: [.anchorsMatchLines])

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png), let snippet = onPasteImage?(png) {
            insertText(snippet, replacementRange: selectedRange())
            applyLiveMarkdownStyling()
            return
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           let snippet = onPasteImage?(png) {
            insertText(snippet, replacementRange: selectedRange())
            applyLiveMarkdownStyling()
            return
        }
        // Paste as plain text so external fonts don't pollute Markdown styling
        if let plain = pb.string(forType: .string) {
            insertText(plain, replacementRange: selectedRange())
            applyLiveMarkdownStyling()
            return
        }
        super.paste(sender)
    }

    /// Click directly on `[ ]` or `[x]` inside the WYSIWYG editor to toggle the checkbox!
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let charIdx = characterIndexForInsertion(at: point)
        let str = string as NSString
        if charIdx < str.length {
            let lineRange = str.lineRange(for: NSRange(location: charIdx, length: 0))
            if let m = Self.taskRegex.firstMatch(in: string, range: lineRange) {
                let boxRange = m.range(at: 2) // "[ ]" or "[x]"
                if charIdx >= boxRange.location && charIdx < boxRange.location + boxRange.length {
                    let current = str.substring(with: boxRange)
                    let toggled = (current == "[x]" || current == "[X]") ? "[ ]" : "[x]"
                    if shouldChangeText(in: boxRange, replacementString: toggled) {
                        textStorage?.replaceCharacters(in: boxRange, with: toggled)
                        didChangeText()
                        return
                    }
                }
            }
        }
        super.mouseDown(with: event)
    }

    func applyFormatAction(_ action: MarkdownFormatAction) {
        window?.makeFirstResponder(self)
        let sel = selectedRange()
        let nsStr = string as NSString
        let selectedText = sel.length > 0 ? nsStr.substring(with: sel) : ""

        switch action {
        case .heading:
            let lineRange = nsStr.lineRange(for: NSRange(location: sel.location, length: 0))
            let line = nsStr.substring(with: lineRange)
            if line.hasPrefix("## ") {
                insertText("# " + String(line.dropFirst(3)), replacementRange: lineRange)
            } else if line.hasPrefix("# ") {
                insertText(String(line.dropFirst(2)), replacementRange: lineRange)
            } else {
                insertText("# " + line, replacementRange: lineRange)
            }
        case .bold:
            let inner = selectedText.isEmpty ? "bold" : selectedText
            insertText("**\(inner)**", replacementRange: sel)
        case .italic:
            let inner = selectedText.isEmpty ? "italic" : selectedText
            insertText("*\(inner)*", replacementRange: sel)
        case .todo:
            let prefix = (sel.location > 0 && nsStr.substring(with: NSRange(location: sel.location - 1, length: 1)) != "\n") ? "\n- [ ] " : "- [ ] "
            insertText(prefix, replacementRange: sel)
        case .bullet:
            let prefix = (sel.location > 0 && nsStr.substring(with: NSRange(location: sel.location - 1, length: 1)) != "\n") ? "\n- " : "- "
            insertText(prefix, replacementRange: sel)
        case .codeBlock:
            let inner = selectedText.isEmpty ? "" : selectedText
            insertText("\n```\n\(inner)\n```\n", replacementRange: sel)
        }
        onTextMutated?(string)
        applyLiveMarkdownStyling()
    }

    func applyLiveMarkdownStyling() {
        guard !hasMarkedText(), let storage = textStorage else { return }
        let fullStr = string
        let nsStr = fullStr as NSString
        let fullRange = NSRange(location: 0, length: nsStr.length)

        let baseFont = NSFont.systemFont(ofSize: baseFontSize, weight: .regular)
        let boldFont = NSFont.systemFont(ofSize: baseFontSize, weight: .bold)
        let italicFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
        let monoFont = NSFont.monospacedSystemFont(ofSize: max(11, baseFontSize - 1), weight: .regular)
        let syntaxMuted = NSColor.labelColor.withAlphaComponent(0.48)
        let codeBg = NSColor.labelColor.withAlphaComponent(0.08)

        let defaultPara = NSMutableParagraphStyle()
        defaultPara.lineSpacing = 4

        let selected = selectedRange()
        storage.beginEditing()

        // 1. Reset base attributes
        storage.setAttributes([
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: defaultPara
        ], range: fullRange)

        // 2. Track fenced code blocks first so inline rules don't touch code
        var codeBlockRanges: [NSRange] = []
        var inCode = false
        var codeStart = 0
        var offset = 0
        for line in fullStr.components(separatedBy: "\n") {
            let lineLen = (line as NSString).length
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                storage.addAttribute(.foregroundColor, value: syntaxMuted, range: NSRange(location: offset, length: lineLen))
                storage.addAttribute(.font, value: monoFont, range: NSRange(location: offset, length: lineLen))
                if !inCode {
                    inCode = true
                    codeStart = offset
                } else {
                    inCode = false
                    let blockLen = (offset + lineLen) - codeStart
                    codeBlockRanges.append(NSRange(location: codeStart, length: blockLen))
                }
            } else if inCode {
                let r = NSRange(location: offset, length: lineLen)
                storage.addAttributes([
                    .font: monoFont,
                    .backgroundColor: codeBg,
                    .foregroundColor: NSColor.labelColor.withAlphaComponent(0.92)
                ], range: r)
            }
            offset += lineLen + 1
        }
        if inCode && codeStart < nsStr.length {
            codeBlockRanges.append(NSRange(location: codeStart, length: nsStr.length - codeStart))
        }

        func isInsideCode(_ range: NSRange) -> Bool {
            codeBlockRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        // 3. Headings (# .. ######)
        for m in Self.headingRegex.matches(in: fullStr, range: fullRange) where !isInsideCode(m.range) {
            let level = m.range(at: 1).length
            let scale: CGFloat = level == 1 ? 1.48 : (level == 2 ? 1.28 : 1.12)
            let hFont = NSFont.systemFont(ofSize: baseFontSize * scale, weight: .bold)
            storage.addAttribute(.font, value: hFont, range: m.range)
            storage.addAttribute(.foregroundColor, value: syntaxMuted, range: m.range(at: 1))
        }

        // 4. Task list checkboxes (- [ ] / - [x])
        for m in Self.taskRegex.matches(in: fullStr, range: fullRange) where !isInsideCode(m.range) {
            let boxRange = m.range(at: 2)
            let contentRange = m.range(at: 4)
            let boxStr = nsStr.substring(with: boxRange)
            let isChecked = (boxStr == "[x]" || boxStr == "[X]")
            storage.addAttributes([
                .font: monoFont,
                .foregroundColor: isChecked ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
            ], range: boxRange)
            if isChecked {
                storage.addAttributes([
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .foregroundColor: NSColor.secondaryLabelColor
                ], range: contentRange)
            }
        }

        // 5. Blockquotes (> ...)
        for m in Self.quoteRegex.matches(in: fullStr, range: fullRange) where !isInsideCode(m.range) {
            storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: m.range(at: 1))
            storage.addAttributes([
                .font: italicFont,
                .foregroundColor: NSColor.secondaryLabelColor
            ], range: m.range(at: 2))
        }

        // 6. Bold (**text**)
        for m in Self.boldRegex.matches(in: fullStr, range: fullRange) where !isInsideCode(m.range) {
            storage.addAttribute(.font, value: boldFont, range: m.range(at: 2))
            storage.addAttribute(.foregroundColor, value: syntaxMuted, range: m.range(at: 1))
            storage.addAttribute(.foregroundColor, value: syntaxMuted, range: m.range(at: 3))
        }

        // 7. Italic (*text*)
        for m in Self.italicRegex.matches(in: fullStr, range: fullRange) where !isInsideCode(m.range) {
            storage.addAttribute(.font, value: italicFont, range: m.range(at: 2))
            storage.addAttribute(.foregroundColor, value: syntaxMuted, range: m.range(at: 1))
            storage.addAttribute(.foregroundColor, value: syntaxMuted, range: m.range(at: 3))
        }

        // 8. Strikethrough (~~text~~)
        for m in Self.strikeRegex.matches(in: fullStr, range: fullRange) where !isInsideCode(m.range) {
            storage.addAttributes([
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .foregroundColor: NSColor.secondaryLabelColor
            ], range: m.range(at: 2))
            storage.addAttribute(.foregroundColor, value: syntaxMuted, range: m.range(at: 1))
            storage.addAttribute(.foregroundColor, value: syntaxMuted, range: m.range(at: 3))
        }

        // 9. Inline code (`code`)
        for m in Self.inlineCodeRegex.matches(in: fullStr, range: fullRange) where !isInsideCode(m.range) {
            storage.addAttributes([
                .font: monoFont,
                .backgroundColor: codeBg
            ], range: m.range(at: 2))
            storage.addAttribute(.foregroundColor, value: syntaxMuted, range: m.range(at: 1))
            storage.addAttribute(.foregroundColor, value: syntaxMuted, range: m.range(at: 3))
        }

        storage.endEditing()

        // Restore typing attributes & cursor
        typingAttributes = [
            .font: baseFont,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: defaultPara
        ]
        if selected.location <= nsStr.length {
            setSelectedRange(selected)
        }
    }
}
