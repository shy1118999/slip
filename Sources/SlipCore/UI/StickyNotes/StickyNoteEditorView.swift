import SwiftUI
import AppKit

/// AppKit NSTextView wrapper for Markdown source editing that intercepts pasted images
/// and turns them into `slip-blob://` Markdown image references.
public struct MarkdownSourceTextView: NSViewRepresentable {
    @Binding public var text: String
    public var fontSize: Double
    public var onPasteImage: (Data) -> String?

    public init(
        text: Binding<String>,
        fontSize: Double = 13.0,
        onPasteImage: @escaping (Data) -> String?
    ) {
        self._text = text
        self.fontSize = fontSize
        self.onPasteImage = onPasteImage
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false

        let textView = ImageAwareMarkdownTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.drawsBackground = false
        textView.font = NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 8, height: 10)
        textView.string = text
        textView.onPasteImage = onPasteImage

        textView.autoresizingMask = [.width]
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true

        scrollView.documentView = textView
        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? ImageAwareMarkdownTextView else { return }
        textView.onPasteImage = onPasteImage
        let targetFont = NSFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .regular)
        if textView.font != targetFont {
            textView.font = targetFont
        }
        if textView.string != text {
            let selected = textView.selectedRange()
            textView.string = text
            let safeLoc = min(selected.location, (text as NSString).length)
            textView.setSelectedRange(NSRange(location: safeLoc, length: 0))
        }
    }

    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownSourceTextView
        init(_ parent: MarkdownSourceTextView) {
            self.parent = parent
        }
        public func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

final class ImageAwareMarkdownTextView: NSTextView {
    var onPasteImage: ((Data) -> String?)?

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png), let snippet = onPasteImage?(png) {
            insertText(snippet, replacementRange: selectedRange())
            return
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]),
           let snippet = onPasteImage?(png) {
            insertText(snippet, replacementRange: selectedRange())
            return
        }
        super.paste(sender)
    }
}
