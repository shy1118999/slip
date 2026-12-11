import SwiftUI
import AppKit
import WebKit

/// True Typora-style WYSIWYG Markdown editor built on a transparent Liquid Glass WKWebView.
/// - Live block conversions (`# `, `## `, `### `, `- [ ] `, `- `, `1. `, `> `, ```` ``` ````, `---`) where Markdown syntax vanishes into real rich visual elements.
/// - Live inline conversions (`**bold**`, `*italic*`, `~~strike~~`, `` `code` ``) with full CJK IME composition safety.
/// - Real clickable visual checkboxes, styled code blocks, inline `slip-blob://` image rendering & paste, and lossless DOM ↔ Markdown sync.
public struct TyporaWYSIWYGEditor: NSViewRepresentable {
    @Binding public var markdown: String
    public var fontSize: Double
    public var placeholder: String
    public var pendingAction: Binding<MarkdownFormatAction?>
    public var database: DatabaseManager
    public var blobStorage: BlobStorage
    public var onPasteImage: (Data) -> String?

    public init(
        markdown: Binding<String>,
        fontSize: Double = 13.5,
        placeholder: String = L10n.t("notes.editor_placeholder"),
        pendingAction: Binding<MarkdownFormatAction?>,
        database: DatabaseManager,
        blobStorage: BlobStorage,
        onPasteImage: @escaping (Data) -> String?
    ) {
        self._markdown = markdown
        self.fontSize = fontSize
        self.placeholder = placeholder
        self.pendingAction = pendingAction
        self.database = database
        self.blobStorage = blobStorage
        self.onPasteImage = onPasteImage
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "slipEditor")

        // Custom URL scheme handler so `slip-blob://<blobId>` renders inline images directly from local BlobStorage
        let schemeHandler = SlipBlobURLSchemeHandler(database: database, blobStorage: blobStorage)
        config.setURLSchemeHandler(schemeHandler, forURLScheme: "slip-blob")

        let webView = TransparentTyporaWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = context.coordinator
        webView.onPasteImageData = { [weak coordinator = context.coordinator] data in
            coordinator?.handlePastedImageData(data)
        }
        webView.onFormatShortcut = { [weak coordinator = context.coordinator] action in
            coordinator?.runFormatAction(action)
        }
        context.coordinator.webView = webView

        webView.loadHTMLString(Self.editorHTML(fontSize: fontSize, placeholder: placeholder), baseURL: URL(string: "slip-local://editor/"))
        return webView
    }

    public static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "slipEditor")
        nsView.navigationDelegate = nil
        if let typoraWeb = nsView as? TransparentTyporaWebView {
            typoraWeb.onPasteImageData = nil
            typoraWeb.onFormatShortcut = nil
        }
        coordinator.webView = nil
    }

    public func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updateFontSizeIfNeeded(fontSize)
        context.coordinator.updatePlaceholderIfNeeded(placeholder)

        if !context.coordinator.isEditingFromWeb && context.coordinator.lastSyncedMarkdown != markdown {
            context.coordinator.pushMarkdownToWeb(markdown)
        }

        if let action = pendingAction.wrappedValue {
            DispatchQueue.main.async {
                self.pendingAction.wrappedValue = nil
                context.coordinator.runFormatAction(action)
            }
        }
    }

    public final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: TyporaWYSIWYGEditor
        weak var webView: WKWebView?
        var isReady = false
        var isEditingFromWeb = false
        var lastSyncedMarkdown: String = ""
        private var lastFontSize: Double = 13.5
        private var lastPlaceholder: String = ""

        init(_ parent: TyporaWYSIWYGEditor) {
            self.parent = parent
            self.lastFontSize = parent.fontSize
            self.lastPlaceholder = parent.placeholder
        }

        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isReady = true
            pushMarkdownToWeb(parent.markdown)
            updateFontSizeIfNeeded(parent.fontSize)
            updatePlaceholderIfNeeded(parent.placeholder)
        }

        public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = navigationAction.request.url,
                  let scheme = url.scheme?.lowercased() else {
                decisionHandler(.cancel)
                return
            }
            if scheme == "slip-local" || scheme == "about" {
                decisionHandler(.allow)
                return
            }
            if scheme == "http" || scheme == "https" {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }

        public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "slipEditor",
                  let dict = message.body as? [String: Any],
                  let type = dict["type"] as? String else { return }

            if type == "change", let md = dict["markdown"] as? String {
                isEditingFromWeb = true
                lastSyncedMarkdown = md
                parent.markdown = md
                isEditingFromWeb = false
            }
        }

        func pushMarkdownToWeb(_ md: String) {
            guard isReady, let webView else { return }
            lastSyncedMarkdown = md
            let escaped = Self.jsStringLiteral(md)
            webView.evaluateJavaScript("window.slipSetMarkdown(\(escaped));", completionHandler: nil)
        }

        func updateFontSizeIfNeeded(_ size: Double) {
            guard isReady, abs(size - lastFontSize) > 0.05, let webView else { return }
            lastFontSize = size
            webView.evaluateJavaScript("document.documentElement.style.setProperty('--font-size', '\(size)px');", completionHandler: nil)
        }

        func updatePlaceholderIfNeeded(_ placeholder: String) {
            guard isReady, placeholder != lastPlaceholder, let webView else { return }
            lastPlaceholder = placeholder
            let escaped = Self.jsStringLiteral(placeholder)
            webView.evaluateJavaScript("document.getElementById('editor').setAttribute('data-placeholder', \(escaped));", completionHandler: nil)
        }

        func runFormatAction(_ action: MarkdownFormatAction) {
            guard isReady, let webView else { return }
            let cmd: String
            switch action {
            case .heading: cmd = "heading"
            case .bold: cmd = "bold"
            case .italic: cmd = "italic"
            case .todo: cmd = "todo"
            case .bullet: cmd = "bullet"
            case .codeBlock: cmd = "codeBlock"
            }
            webView.evaluateJavaScript("window.slipExecAction('\(cmd)');", completionHandler: nil)
        }

        func handlePastedImageData(_ data: Data) {
            guard let snippet = parent.onPasteImage(data) else { return }
            // Extract slip-blob://... URL from `![image](slip-blob://...)`
            if let start = snippet.range(of: "("), let end = snippet.range(of: ")", range: start.upperBound..<snippet.endIndex) {
                let blobURL = String(snippet[start.upperBound..<end.lowerBound])
                let escaped = Self.jsStringLiteral(blobURL)
                webView?.evaluateJavaScript("window.slipInsertImage(\(escaped));", completionHandler: nil)
            }
        }

        private static func jsStringLiteral(_ str: String) -> String {
            guard let data = try? JSONEncoder().encode(str),
                  let json = String(data: data, encoding: .utf8) else {
                return "\"\""
            }
            return json
        }
    }

    // MARK: - Self-contained Typora-style WYSIWYG HTML/CSS/JS

    private static func editorHTML(fontSize: Double, placeholder: String) -> String {
        let escapedPlaceholder = placeholder
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          :root {
            --font-size: \(fontSize)px;
            --text: rgba(24, 24, 28, 0.94);
            --muted: rgba(24, 24, 28, 0.62);
            --code-bg: rgba(0, 0, 0, 0.065);
            --quote-bg: rgba(0, 0, 0, 0.045);
            --border: rgba(0, 0, 0, 0.12);
            --accent: #0066dd;
            --cb-border: rgba(24, 24, 28, 0.36);
          }
          @media (prefers-color-scheme: dark) {
            :root {
              --text: rgba(246, 246, 250, 0.95);
              --muted: rgba(246, 246, 250, 0.64);
              --code-bg: rgba(255, 255, 255, 0.095);
              --quote-bg: rgba(255, 255, 255, 0.06);
              --border: rgba(255, 255, 255, 0.16);
              --accent: #389bff;
              --cb-border: rgba(246, 246, 250, 0.42);
            }
          }
          * { box-sizing: border-box; }
          ::selection { background: rgba(10, 132, 255, 0.24); }
          html, body {
            margin: 0; padding: 0; height: 100%;
            overflow-y: auto;
            overflow-x: hidden;
            background: transparent;
            color: var(--text);
            cursor: text;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif;
            font-size: var(--font-size);
            line-height: 1.65;
            -webkit-font-smoothing: antialiased;
          }
          ::-webkit-scrollbar { width: 5px; height: 5px; }
          ::-webkit-scrollbar-track { background: transparent; }
          ::-webkit-scrollbar-thumb {
            background: rgba(128, 128, 128, 0.28);
            border-radius: 99px;
          }
          ::-webkit-scrollbar-thumb:hover {
            background: rgba(128, 128, 128, 0.48);
          }
          #editor {
            min-height: 100%;
            padding: 14px 16px 24px 16px;
            outline: none;
            word-wrap: break-word;
            position: relative;
          }
          #editor.is-empty::before {
            content: attr(data-placeholder);
            color: var(--muted);
            pointer-events: none;
            position: absolute;
            top: 14px;
            left: 16px;
            right: 16px;
          }
          h1, h2, h3, h4, h5, h6 {
            margin: 10px 0 6px 0;
            font-weight: 700;
            letter-spacing: -0.015em;
            line-height: 1.32;
          }
          #editor > h1:first-child, #editor > h2:first-child { margin-top: 2px; }
          h1 { font-size: 1.48em; }
          h2 { font-size: 1.26em; }
          h3 { font-size: 1.10em; }
          p, div { margin: 4px 0; }
          blockquote {
            margin: 8px 0;
            padding: 6px 12px;
            background: var(--quote-bg);
            border-left: 3px solid var(--accent);
            border-radius: 0 8px 8px 0;
            color: var(--muted);
          }
          code {
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 0.88em;
            background: var(--code-bg);
            padding: 1.5px 5.5px;
            border-radius: 5px;
          }
          pre {
            margin: 8px 0;
            padding: 10px 13px;
            background: var(--code-bg);
            border: 0.5px solid var(--border);
            border-radius: 10px;
            overflow-x: auto;
            font-family: "SF Mono", ui-monospace, Menlo, monospace;
            font-size: 0.86em;
            line-height: 1.55;
            white-space: pre-wrap;
          }
          pre code { background: none; padding: 0; border-radius: 0; font-size: inherit; }
          ul, ol { margin: 5px 0; padding-left: 20px; }
          li { margin: 3px 0; }
          li::marker { color: var(--muted); }
          hr {
            border: none;
            height: 1px;
            background: linear-gradient(90deg, transparent, var(--border), transparent);
            margin: 12px 0;
          }
          a { color: var(--accent); text-decoration: none; }
          a:hover { text-decoration: underline; }
          .task-item {
            display: flex;
            align-items: flex-start;
            gap: 9px;
            margin: 5px 0;
          }
          .task-item input[type="checkbox"] {
            -webkit-appearance: none;
            appearance: none;
            margin: 3.5px 0 0 0;
            width: 16px;
            height: 16px;
            border-radius: 5px;
            border: 1.5px solid var(--cb-border);
            background: transparent;
            cursor: pointer;
            flex-shrink: 0;
            position: relative;
            transition: background 0.14s ease, border-color 0.14s ease, transform 0.1s ease;
          }
          .task-item input[type="checkbox"]:hover {
            border-color: var(--accent);
            transform: scale(1.06);
          }
          .task-item input[type="checkbox"]:checked {
            background: var(--accent);
            border-color: var(--accent);
          }
          .task-item input[type="checkbox"]:checked::after {
            content: '';
            position: absolute;
            left: 4.5px;
            top: 1.5px;
            width: 4.5px;
            height: 8.5px;
            border: solid #fff;
            border-width: 0 1.8px 1.8px 0;
            transform: rotate(42deg);
          }
          .task-item .task-text {
            flex: 1;
            min-height: 1.4em;
            outline: none;
          }
          .task-item.checked .task-text {
            text-decoration: line-through;
            color: var(--muted);
          }
          img.slip-img {
            max-width: 100%;
            border-radius: 10px;
            margin: 8px 0;
            display: block;
            box-shadow: 0 2px 10px rgba(0, 0, 0, 0.12);
          }
        </style>
        </head>
        <body>
        <div id="editor" contenteditable="true" spellcheck="false" data-placeholder="\(escapedPlaceholder)"></div>
        <script>
        const editor = document.getElementById('editor');
        try { document.execCommand('defaultParagraphSeparator', false, 'p'); } catch (e) {}
        let isComposing = false;
        let suppressEmit = false;
        const undoStack = [];
        const redoStack = [];
        let hasSnapshot = false;
        let lastSnapshotMd = '';

        function updateEmptyState() {
          const hasMedia = !!editor.querySelector('img, hr, pre, .task-item');
          const txt = (editor.textContent || '').replace(/\\u200B/g, '').trim();
          editor.classList.toggle('is-empty', !hasMedia && txt.length === 0);
        }

        function recordUndoSnapshot(md) {
          if (hasSnapshot && md === lastSnapshotMd) return;
          if (hasSnapshot) {
            undoStack.push(lastSnapshotMd);
            if (undoStack.length > 80) undoStack.shift();
          }
          redoStack.length = 0;
          lastSnapshotMd = md;
          hasSnapshot = true;
        }

        window.slipUndo = function() {
          if (undoStack.length === 0) return;
          const prevMd = undoStack.pop();
          redoStack.push(lastSnapshotMd);
          lastSnapshotMd = prevMd;
          hasSnapshot = true;
          suppressEmit = true;
          editor.innerHTML = markdownToHTML(prevMd);
          suppressEmit = false;
          placeCaretAtEnd(editor);
          emitChange(true);
        };

        window.slipRedo = function() {
          if (redoStack.length === 0) return;
          const nextMd = redoStack.pop();
          undoStack.push(lastSnapshotMd);
          lastSnapshotMd = nextMd;
          hasSnapshot = true;
          suppressEmit = true;
          editor.innerHTML = markdownToHTML(nextMd);
          suppressEmit = false;
          placeCaretAtEnd(editor);
          emitChange(true);
        };

        window.slipInsertText = function(text) {
          if (!text) return;
          editor.focus();
          document.execCommand('insertText', false, text);
          emitChange();
        };

        function escapeHTML(s) {
          return s.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
        }

        function renderInline(text) {
          let s = escapeHTML(text);
          const tokens = [];
          const hold = (html) => {
            const idx = tokens.length;
            tokens.push(html);
            return '\\u0000T' + idx + '\\u0000';
          };
          // Protect inline code, slip-blob images, and http(s) links before applying emphasis regexes
          s = s.replace(/`([^`]+)`/g, (_, c) => hold('<code>' + c + '</code>'));
          s = s.replace(/!\\[([^\\]]*)\\]\\((slip-blob:\\/\\/[a-zA-Z0-9_-]+)\\)/g, (_, alt, src) => hold('<img class="slip-img" alt="' + alt + '" src="' + src + '" />'));
          s = s.replace(/\\[([^\\]]+)\\]\\((https?:\\/\\/[^)\\s]+)\\)/g, (_, label, href) => hold('<a href="' + href + '">' + label + '</a>'));
          s = s.replace(/\\*\\*([^*]+)\\*\\*/g, '<strong>$1</strong>');
          s = s.replace(/~~([^~]+)~~/g, '<del>$1</del>');
          s = s.replace(/(^|[^*])\\*([^*]+)\\*(?!\\*)/g, '$1<em>$2</em>');
          s = s.replace(/\\u0000T(\\d+)\\u0000/g, (_, idx) => tokens[Number(idx)] || '');
          return s;
        }

        function markdownToHTML(md) {
          if (!md || !md.trim()) return '<p><br></p>';
          const lines = md.split('\\n');
          let html = '';
          let i = 0;
          while (i < lines.length) {
            const line = lines[i];
            const trim = line.trim();

            if (trim.startsWith('```') || trim.startsWith('~~~')) {
              const fence = trim.startsWith('```') ? '```' : '~~~';
              const lang = trim.slice(3).trim();
              let codeLines = [];
              i++;
              while (i < lines.length && !lines[i].trim().startsWith(fence)) {
                codeLines.push(lines[i]);
                i++;
              }
              if (i < lines.length) i++;
              html += '<pre data-lang="' + escapeHTML(lang) + '"><code>' + escapeHTML(codeLines.join('\\n')) + '</code></pre>';
              continue;
            }
            if (/^#{1,6}\\s+/.test(line)) {
              const m = line.match(/^(#{1,6})\\s+(.*)$/);
              const lvl = m[1].length;
              html += '<h' + lvl + '>' + renderInline(m[2]) + '</h' + lvl + '>';
              i++; continue;
            }
            if (/^\\s*[-*+]\\s+\\[([ xX])\\]\\s*(.*)$/.test(line)) {
              const m = line.match(/^\\s*[-*+]\\s+\\[([ xX])\\]\\s*(.*)$/);
              const checked = (m[1] === 'x' || m[1] === 'X');
              html += '<div class="task-item' + (checked ? ' checked' : '') + '"><input type="checkbox"' + (checked ? ' checked' : '') + ' contenteditable="false" /><span class="task-text">' + (renderInline(m[2]) || '<br>') + '</span></div>';
              i++; continue;
            }
            if (/^\\s*[-*+]\\s+(.*)$/.test(line)) {
              let items = [];
              while (i < lines.length && /^\\s*[-*+]\\s+(?!\\[[ xX]\\])(.*)$/.test(lines[i])) {
                items.push('<li>' + renderInline(lines[i].replace(/^\\s*[-*+]\\s+/, '')) + '</li>');
                i++;
              }
              html += '<ul>' + items.join('') + '</ul>';
              continue;
            }
            if (/^\\s*\\d+\\.\\s+(.*)$/.test(line)) {
              let items = [];
              while (i < lines.length && /^\\s*\\d+\\.\\s+(.*)$/.test(lines[i])) {
                items.push('<li>' + renderInline(lines[i].replace(/^\\s*\\d+\\.\\s+/, '')) + '</li>');
                i++;
              }
              html += '<ol>' + items.join('') + '</ol>';
              continue;
            }
            if (/^>\\s*(.*)$/.test(line)) {
              html += '<blockquote>' + renderInline(line.replace(/^>\\s*/, '')) + '</blockquote>';
              i++; continue;
            }
            if (trim === '---' || trim === '***') {
              html += '<hr />';
              i++; continue;
            }
            if (trim === '') {
              html += '<p><br></p>';
              i++; continue;
            }
            html += '<p>' + renderInline(line) + '</p>';
            i++;
          }
          return html;
        }

        function inlineNodeToMarkdown(node) {
          if (node.nodeType === Node.TEXT_NODE) return (node.nodeValue || '').replace(/\\u200B/g, '');
          if (node.nodeType !== Node.ELEMENT_NODE) return '';
          const tag = node.tagName.toLowerCase();
          if (tag === 'br') {
            return node.nextSibling ? '\\n' : '';
          }
          if (tag === 'img') return '![' + (node.alt || 'image') + '](' + (node.getAttribute('src') || '') + ')';
          let inner = '';
          for (const child of node.childNodes) inner += inlineNodeToMarkdown(child);
          if (tag === 'strong' || tag === 'b') return inner ? '**' + inner + '**' : '';
          if (tag === 'em' || tag === 'i') return inner ? '*' + inner + '*' : '';
          if (tag === 'del' || tag === 's' || tag === 'strike') return inner ? '~~' + inner + '~~' : '';
          if (tag === 'code') return inner ? '`' + inner + '`' : '';
          if (tag === 'a') return '[' + inner + '](' + (node.getAttribute('href') || '') + ')';
          return inner;
        }

        function domToMarkdown() {
          const out = [];
          for (const child of editor.childNodes) {
            if (child.nodeType === Node.TEXT_NODE) {
              const t = (child.nodeValue || '').replace(/\\u200B/g, '');
              if (t.length) out.push(t);
              continue;
            }
            if (child.nodeType !== Node.ELEMENT_NODE) continue;
            const tag = child.tagName.toLowerCase();
            if (child.classList && child.classList.contains('task-item')) {
              const cb = child.querySelector('input[type="checkbox"]');
              const span = child.querySelector('.task-text');
              const mark = (cb && cb.checked) ? 'x' : ' ';
              out.push('- [' + mark + '] ' + (span ? inlineNodeToMarkdown(span) : ''));
            } else if (/^h[1-6]$/.test(tag)) {
              const lvl = parseInt(tag[1], 10);
              out.push('#'.repeat(lvl) + ' ' + inlineNodeToMarkdown(child));
            } else if (tag === 'blockquote') {
              out.push('> ' + inlineNodeToMarkdown(child));
            } else if (tag === 'pre') {
              const lang = child.getAttribute('data-lang') || '';
              const code = child.innerText.replace(/\\n$/, '');
              out.push('```' + lang + '\\n' + code + '\\n```');
            } else if (tag === 'ul') {
              for (const li of child.querySelectorAll(':scope > li')) {
                out.push('- ' + inlineNodeToMarkdown(li));
              }
            } else if (tag === 'ol') {
              let n = 1;
              for (const li of child.querySelectorAll(':scope > li')) {
                out.push((n++) + '. ' + inlineNodeToMarkdown(li));
              }
            } else if (tag === 'hr') {
              out.push('---');
            } else {
              out.push(inlineNodeToMarkdown(child));
            }
          }
          return out.join('\\n');
        }

        function emitChange(skipHistory) {
          updateEmptyState();
          if (suppressEmit) return;
          const md = domToMarkdown().replace(/\\u200B/g, '');
          if (!skipHistory) recordUndoSnapshot(md);
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.slipEditor) {
            window.webkit.messageHandlers.slipEditor.postMessage({ type: 'change', markdown: md });
          }
        }

        function currentBlockElement() {
          const sel = window.getSelection();
          if (!sel || !sel.rangeCount) return null;
          let node = sel.anchorNode;
          if (node && node.nodeType === Node.TEXT_NODE && node.parentNode === editor) {
            const p = document.createElement('p');
            const offset = sel.anchorOffset;
            editor.insertBefore(p, node);
            p.appendChild(node);
            const range = document.createRange();
            range.setStart(node, Math.min(offset, node.length));
            range.collapse(true);
            sel.removeAllRanges();
            sel.addRange(range);
            return p;
          }
          while (node && node !== editor) {
            if (node.nodeType === Node.ELEMENT_NODE && node.parentNode === editor) return node;
            node = node.parentNode;
          }
          return null;
        }

        function placeCaretAtEnd(el) {
          const range = document.createRange();
          range.selectNodeContents(el);
          range.collapse(false);
          const sel = window.getSelection();
          sel.removeAllRanges();
          sel.addRange(range);
        }

        function convertCurrentBlockIfMarkdownTrigger() {
          const sel = window.getSelection();
          if (!sel || !sel.isCollapsed || !sel.rangeCount) return false;
          const block = currentBlockElement();
          if (!block) return false;
          const tag = block.tagName.toLowerCase();
          if (tag === 'pre' || block.classList.contains('task-item')) return false;

          const text = block.textContent || '';

          // Headings: # .. ###### + space
          let m = text.match(/^(#{1,6})\\s(.*)$/);
          if (m) {
            const h = document.createElement('h' + m[1].length);
            h.innerHTML = m[2] ? renderInline(m[2]) : '<br>';
            block.replaceWith(h);
            placeCaretAtEnd(h);
            return true;
          }
          // Task checkbox: - [ ] / - [x] / []
          m = text.match(/^(?:[-*+]\\s+)?\\[([ xX]?)\\]\\s(.*)$/);
          if (m) {
            const checked = (m[1] === 'x' || m[1] === 'X');
            const div = document.createElement('div');
            div.className = 'task-item' + (checked ? ' checked' : '');
            div.innerHTML = '<input type="checkbox"' + (checked ? ' checked' : '') + ' contenteditable="false" /><span class="task-text"></span>';
            const span = div.querySelector('.task-text');
            span.textContent = m[2];
            if (!span.textContent) span.innerHTML = '<br>';
            block.replaceWith(div);
            placeCaretAtEnd(span);
            return true;
          }
          // Blockquote: > + space
          m = text.match(/^>\\s(.*)$/);
          if (m) {
            const bq = document.createElement('blockquote');
            bq.textContent = m[1];
            if (!bq.textContent) bq.innerHTML = '<br>';
            block.replaceWith(bq);
            placeCaretAtEnd(bq);
            return true;
          }
          // Unordered list: - or * + space
          m = text.match(/^[-*+]\\s(.*)$/);
          if (m) {
            const ul = document.createElement('ul');
            const li = document.createElement('li');
            li.textContent = m[1];
            if (!li.textContent) li.innerHTML = '<br>';
            ul.appendChild(li);
            block.replaceWith(ul);
            placeCaretAtEnd(li);
            return true;
          }
          // Ordered list: 1. + space
          m = text.match(/^1\\.\\s(.*)$/);
          if (m) {
            const ol = document.createElement('ol');
            const li = document.createElement('li');
            li.textContent = m[1];
            if (!li.textContent) li.innerHTML = '<br>';
            ol.appendChild(li);
            block.replaceWith(ol);
            placeCaretAtEnd(li);
            return true;
          }
          // Code block: ``` + optional lang + space
          m = text.match(/^```([a-zA-Z0-9_-]*)\\s$/);
          if (m) {
            const pre = document.createElement('pre');
            pre.setAttribute('data-lang', m[1] || '');
            const code = document.createElement('code');
            code.innerHTML = '<br>';
            pre.appendChild(code);
            block.replaceWith(pre);
            placeCaretAtEnd(code);
            return true;
          }
          // Horizontal rule: --- + space
          if (text === '--- ') {
            const hr = document.createElement('hr');
            const p = document.createElement('p');
            p.innerHTML = '<br>';
            block.replaceWith(hr);
            hr.after(p);
            placeCaretAtEnd(p);
            return true;
          }
          return false;
        }

        function convertInlineTriggers() {
          const sel = window.getSelection();
          if (!sel || !sel.isCollapsed || !sel.rangeCount) return;
          const node = sel.anchorNode;
          if (!node || node.nodeType !== Node.TEXT_NODE) return;
          if (node.parentElement && node.parentElement.closest('pre')) return;

          const text = node.nodeValue || '';
          const caret = sel.anchorOffset;
          const before = text.slice(0, caret);

          const rules = [
            { regex: /\\*\\*([^*]+)\\*\\*$/, tag: 'strong' },
            { regex: /~~([^~]+)~~$/, tag: 'del' },
            { regex: /`([^`]+)`$/, tag: 'code' },
            { regex: /(?:^|[^*])\\*([^*]+)\\*$/, tag: 'em', keepPrefix: true }
          ];

          for (const rule of rules) {
            const m = before.match(rule.regex);
            if (!m) continue;
            const fullMatch = m[0];
            const inner = m[1];
            const prefix = (rule.keepPrefix && fullMatch.length > inner.length + 2) ? fullMatch[0] : '';
            const matchStart = caret - fullMatch.length + prefix.length;
            const beforeText = text.slice(0, matchStart);
            const afterText = text.slice(caret);

            const el = document.createElement(rule.tag);
            el.textContent = inner;
            const trail = document.createTextNode(afterText || '\\u200B');

            const frag = document.createDocumentFragment();
            if (beforeText) frag.appendChild(document.createTextNode(beforeText));
            frag.appendChild(el);
            frag.appendChild(trail);

            node.parentNode.replaceChild(frag, node);
            const range = document.createRange();
            range.setStart(trail, afterText ? 0 : 1);
            range.collapse(true);
            sel.removeAllRanges();
            sel.addRange(range);
            return;
          }
        }

        editor.addEventListener('compositionstart', () => { isComposing = true; });
        editor.addEventListener('compositionend', () => {
          isComposing = false;
          convertCurrentBlockIfMarkdownTrigger();
          convertInlineTriggers();
          emitChange();
        });

        editor.addEventListener('input', () => {
          if (isComposing) return;
          convertCurrentBlockIfMarkdownTrigger();
          convertInlineTriggers();
          emitChange();
        });

        editor.addEventListener('change', (e) => {
          if (e.target && e.target.type === 'checkbox') {
            const task = e.target.closest('.task-item');
            if (task) task.classList.toggle('checked', e.target.checked);
            emitChange();
          }
        });

        editor.addEventListener('paste', (e) => {
          const text = e.clipboardData && e.clipboardData.getData('text/plain');
          if (text) {
            e.preventDefault();
            document.execCommand('insertText', false, text);
            emitChange();
          }
        });

        editor.addEventListener('keydown', (e) => {
          if (isComposing || e.isComposing || e.keyCode === 229) return;
          if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'z') {
            if (e.shiftKey) {
              if (redoStack.length > 0) {
                e.preventDefault();
                window.slipRedo();
                return;
              }
            } else if (undoStack.length > 0) {
              e.preventDefault();
              window.slipUndo();
              return;
            }
          }
          const block = currentBlockElement();

          // Tab inside code block inserts 2 spaces instead of leaving editor
          if (e.key === 'Tab' && block && block.tagName.toLowerCase() === 'pre') {
            e.preventDefault();
            document.execCommand('insertText', false, '  ');
            emitChange();
            return;
          }

          // Backspace on empty task / heading / blockquote / code block cleanly resets to <p>
          if (e.key === 'Backspace' && block) {
            const tag = block.tagName.toLowerCase();
            const isSpecial = block.classList.contains('task-item') || /^h[1-6]$/.test(tag) || tag === 'blockquote' || tag === 'pre';
            const textContent = block.classList.contains('task-item')
              ? (block.querySelector('.task-text')?.textContent || '')
              : (block.textContent || '');
            if (isSpecial && textContent.trim() === '') {
              e.preventDefault();
              const p = document.createElement('p');
              p.innerHTML = '<br>';
              block.replaceWith(p);
              placeCaretAtEnd(p);
              emitChange();
              return;
            }
          }

          if (e.key === 'Enter' && !e.shiftKey) {
            if (block && block.tagName.toLowerCase() === 'blockquote' && block.textContent.trim() === '') {
              e.preventDefault();
              const p = document.createElement('p');
              p.innerHTML = '<br>';
              block.replaceWith(p);
              placeCaretAtEnd(p);
              emitChange();
              return;
            }
            if (block && block.classList.contains('task-item')) {
              e.preventDefault();
              const span = block.querySelector('.task-text');
              if (!span || !span.textContent.trim()) {
                // Empty task -> exit task list into normal paragraph
                const p = document.createElement('p');
                p.innerHTML = '<br>';
                block.replaceWith(p);
                placeCaretAtEnd(p);
              } else {
                const next = document.createElement('div');
                next.className = 'task-item';
                next.innerHTML = '<input type="checkbox" contenteditable="false" /><span class="task-text"><br></span>';
                block.after(next);
                placeCaretAtEnd(next.querySelector('.task-text'));
              }
              emitChange();
              return;
            }
            if (block && block.tagName.toLowerCase() === 'pre') {
              // Exit code block on Cmd+Enter or Enter on a trailing blank line when caret is at the end
              const codeText = block.innerText || '';
              const sel = window.getSelection();
              let caretAtEnd = false;
              if (sel && sel.isCollapsed && sel.rangeCount) {
                const tailRange = document.createRange();
                tailRange.setStart(sel.anchorNode, sel.anchorOffset);
                tailRange.setEnd(block, block.childNodes.length);
                caretAtEnd = tailRange.toString().replace(/\\u200B/g, '').length === 0;
              }
              const endsWithDoubleNewline = caretAtEnd && codeText.endsWith('\\n\\n');
              if (e.metaKey || endsWithDoubleNewline) {
                e.preventDefault();
                if (endsWithDoubleNewline) {
                  const codeEl = block.querySelector('code') || block;
                  codeEl.textContent = codeText.replace(/\\n\\n$/, '');
                }
                const p = document.createElement('p');
                p.innerHTML = '<br>';
                block.after(p);
                placeCaretAtEnd(p);
                emitChange();
              }
              return;
            }
            if (block && block.textContent.trim().startsWith('```')) {
              e.preventDefault();
              const lang = block.textContent.trim().slice(3).trim();
              const pre = document.createElement('pre');
              pre.setAttribute('data-lang', lang);
              const code = document.createElement('code');
              code.innerHTML = '<br>';
              pre.appendChild(code);
              block.replaceWith(pre);
              placeCaretAtEnd(code);
              emitChange();
              return;
            }
          }
        });

        window.slipSetMarkdown = function(md) {
          suppressEmit = true;
          editor.innerHTML = markdownToHTML(md);
          undoStack.length = 0;
          redoStack.length = 0;
          lastSnapshotMd = md || '';
          hasSnapshot = true;
          updateEmptyState();
          suppressEmit = false;
        };

        window.slipInsertImage = function(url) {
          editor.focus();
          const img = document.createElement('img');
          img.className = 'slip-img';
          img.src = url;
          img.alt = 'image';
          const p = document.createElement('p');
          p.appendChild(img);
          editor.appendChild(p);
          emitChange();
        };

        window.slipExecAction = function(action) {
          editor.focus();
          const block = currentBlockElement();
          if (action === 'bold') {
            document.execCommand('bold', false, null);
          } else if (action === 'italic') {
            document.execCommand('italic', false, null);
          } else if (action === 'heading') {
            if (block && block.tagName.toLowerCase() === 'h1') {
              const h2 = document.createElement('h2');
              h2.innerHTML = block.innerHTML;
              block.replaceWith(h2);
              placeCaretAtEnd(h2);
            } else if (block && block.tagName.toLowerCase() === 'h2') {
              const p = document.createElement('p');
              p.innerHTML = block.innerHTML;
              block.replaceWith(p);
              placeCaretAtEnd(p);
            } else if (block) {
              const h1 = document.createElement('h1');
              h1.innerHTML = block.innerHTML;
              block.replaceWith(h1);
              placeCaretAtEnd(h1);
            } else {
              const h1 = document.createElement('h1');
              h1.innerHTML = '<br>';
              editor.appendChild(h1);
              placeCaretAtEnd(h1);
            }
          } else if (action === 'todo') {
            const div = document.createElement('div');
            div.className = 'task-item';
            div.innerHTML = '<input type="checkbox" contenteditable="false" /><span class="task-text"><br></span>';
            if (block) block.after(div); else editor.appendChild(div);
            placeCaretAtEnd(div.querySelector('.task-text'));
          } else if (action === 'bullet') {
            document.execCommand('insertUnorderedList', false, null);
          } else if (action === 'codeBlock') {
            const pre = document.createElement('pre');
            const code = document.createElement('code');
            code.innerHTML = '<br>';
            pre.appendChild(code);
            if (block) block.after(pre); else editor.appendChild(pre);
            placeCaretAtEnd(code);
          }
          emitChange();
        };
        </script>
        </body>
        </html>
        """
    }
}

private final class TransparentTyporaWebView: WKWebView {
    var onPasteImageData: ((Data) -> Void)?
    var onFormatShortcut: ((MarkdownFormatAction) -> Void)?

    private func tryPasteImageFromPasteboard() -> Bool {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png) {
            onPasteImageData?(png)
            return true
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            onPasteImageData?(png)
            return true
        }
        return false
    }

    @objc func paste(_ sender: Any?) {
        if tryPasteImageFromPasteboard() {
            return
        }
        if let plain = NSPasteboard.general.string(forType: .string), !plain.isEmpty,
           let data = try? JSONEncoder().encode(plain),
           let literal = String(data: data, encoding: .utf8) {
            evaluateJavaScript("window.slipInsertText(\(literal));", completionHandler: nil)
        }
    }

    @objc func undo(_ sender: Any?) {
        evaluateJavaScript("window.slipUndo();", completionHandler: nil)
    }

    @objc func redo(_ sender: Any?) {
        evaluateJavaScript("window.slipRedo();", completionHandler: nil)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            if chars == "v" && tryPasteImageFromPasteboard() {
                return true
            }
            if chars == "b" {
                onFormatShortcut?(.bold)
                return true
            }
            if chars == "i" {
                onFormatShortcut?(.italic)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class SlipBlobURLSchemeHandler: NSObject, WKURLSchemeHandler {
    private let database: DatabaseManager
    private let blobStorage: BlobStorage

    init(database: DatabaseManager, blobStorage: BlobStorage) {
        self.database = database
        self.blobStorage = blobStorage
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let blobId = url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let blob = try? database.fetchBlob(id: blobId),
              let data = blobStorage.readData(relativePath: blob.relativePath) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let response = URLResponse(url: url, mimeType: blob.mimeType, expectedContentLength: data.count, textEncodingName: nil)
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}
