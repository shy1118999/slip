import Foundation

public struct LANSharedPayload: Sendable {
    public let items: [ClipItem]
    public let stickyNote: StickyNote?

    public init(items: [ClipItem] = [], stickyNote: StickyNote? = nil) {
        self.items = items
        self.stickyNote = stickyNote
    }
}

public enum WebTemplates {
    public static func renderPage(
        sessionToken: String,
        payload: LANSharedPayload,
        allowUpload: Bool,
        requiresPasscode: Bool,
        maxUploadMB: Int
    ) -> String {
        let cardsHTML = requiresPasscode ? "" : buildCardsHTML(sessionToken: sessionToken, payload: payload)
        let uploadSection = allowUpload ? buildUploadSection(sessionToken: sessionToken, maxUploadMB: maxUploadMB) : ""
        let authOverlay = requiresPasscode ? buildPasscodeOverlay(sessionToken: sessionToken) : ""

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Slip — LAN Quick Transfer</title>
        <style>
          :root {
            --bg: #f5f5f7; --card: #ffffff; --text: #1c1c1e; --sub: #6e6e73;
            --border: rgba(0,0,0,0.08); --accent: #007aff; --code-bg: #f0f1f4;
          }
          @media (prefers-color-scheme: dark) {
            :root {
              --bg: #121214; --card: #1e1e21; --text: #f5f5f7; --sub: #98989d;
              --border: rgba(255,255,255,0.1); --accent: #0a84ff; --code-bg: #2c2c2e;
            }
          }
          * { box-sizing: border-box; }
          body { margin: 0; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
                 background: var(--bg); color: var(--text); padding: 16px; line-height: 1.5; }
          .container { max-width: 680px; margin: 0 auto; }
          header { display: flex; align-items: center; justify-content: space-between; margin-bottom: 16px; }
          header h1 { font-size: 20px; margin: 0; }
          .badge { font-size: 12px; color: var(--sub); background: var(--card); border: 1px solid var(--border);
                   padding: 3px 10px; border-radius: 999px; }
          .card { background: var(--card); border: 1px solid var(--border); border-radius: 14px;
                  padding: 16px; margin-bottom: 14px; box-shadow: 0 2px 10px rgba(0,0,0,0.04); }
          .card-head { display: flex; justify-content: space-between; align-items: center; margin-bottom: 10px;
                       font-size: 13px; color: var(--sub); font-weight: 600; }
          pre, code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 13px; }
          pre { background: var(--code-bg); padding: 12px; border-radius: 8px; overflow-x: auto; white-space: pre-wrap; word-break: break-word; }
          .btn { display: inline-flex; align-items: center; gap: 6px; border: none; border-radius: 8px;
                 padding: 8px 14px; font-size: 14px; font-weight: 600; cursor: pointer;
                 background: var(--accent); color: #fff; text-decoration: none;
                 transition: opacity 0.15s ease, transform 0.1s ease; }
          .btn:hover:not(:disabled) { opacity: 0.88; }
          .btn:active:not(:disabled) { transform: scale(0.98); }
          .btn:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
          .btn:disabled { opacity: 0.5; cursor: not-allowed; }
          .btn-secondary { background: var(--code-bg); color: var(--text); }
          .btn-row { display: flex; flex-wrap: wrap; gap: 8px; margin-top: 12px; }
          img.preview { max-width: 100%; border-radius: 8px; display: block; margin-top: 6px; }
          textarea { width: 100%; min-height: 92px; padding: 10px; border-radius: 10px;
                     border: 1px solid var(--border); background: var(--bg); color: var(--text);
                     font-size: 15px; font-family: inherit; resize: vertical; }
          .status { font-size: 13px; color: var(--sub); margin-top: 8px; min-height: 20px; }
          .overlay { position: fixed; inset: 0; background: var(--bg); display: flex; align-items: center;
                     justify-content: center; z-index: 99; padding: 20px; }
          .overlay-box { background: var(--card); border: 1px solid var(--border); border-radius: 16px;
                         padding: 24px; width: 100%; max-width: 320px; text-align: center; }
          .overlay-box input { width: 100%; font-size: 24px; letter-spacing: 6px; text-align: center;
                               padding: 10px; border-radius: 10px; border: 1px solid var(--border);
                               background: var(--bg); color: var(--text); margin: 12px 0; }
          .md-body h1, .md-body h2, .md-body h3 { margin-top: 12px; margin-bottom: 6px; }
          .md-body ul { padding-left: 20px; }
          .md-body blockquote { border-left: 3px solid var(--accent); margin: 8px 0; padding-left: 12px; color: var(--sub); }
          .hidden { display: none !important; }
        </style>
        </head>
        <body>
        \(authOverlay)
        <div class="container \(requiresPasscode ? "hidden" : "")" id="mainApp">
          <header>
            <h1>Slip LAN Transfer</h1>
            <span class="badge">Local Wi-Fi</span>
          </header>
          <div id="cardsContainer">\(cardsHTML)</div>
          \(uploadSection)
        </div>
        <script>
        let slipAuthToken = '';
        function showCopied(btn) {
          if (!btn.dataset.origLabel) btn.dataset.origLabel = btn.textContent;
          if (btn._copyTimer) clearTimeout(btn._copyTimer);
          btn.textContent = 'Copied!';
          btn._copyTimer = setTimeout(() => {
            btn.textContent = btn.dataset.origLabel;
            btn._copyTimer = null;
          }, 1400);
        }
        function copyText(text, btn) {
          if (navigator.clipboard && window.isSecureContext) {
            navigator.clipboard.writeText(text).then(() => showCopied(btn)).catch(() => fallbackCopy(text, btn));
            return;
          }
          fallbackCopy(text, btn);
        }
        function fallbackCopy(text, btn) {
          const ta = document.createElement('textarea');
          ta.value = text;
          ta.style.position = 'fixed';
          ta.style.left = '-9999px';
          ta.setAttribute('readonly', '');
          document.body.appendChild(ta);
          ta.select();
          ta.setSelectionRange(0, text.length);
          let ok = false;
          try { ok = document.execCommand('copy'); } catch (e) { ok = false; }
          document.body.removeChild(ta);
          if (ok) {
            showCopied(btn);
          } else {
            if (!btn.dataset.origLabel) btn.dataset.origLabel = btn.textContent;
            btn.textContent = 'Select & Copy';
            setTimeout(() => { if (btn.dataset.origLabel) btn.textContent = btn.dataset.origLabel; }, 1600);
          }
        }
        function copyFromId(elId, btn) {
          const el = document.getElementById(elId);
          if (el) copyText(el.value || el.textContent || '', btn);
        }
        function authHeaders(extra) {
          const h = Object.assign({}, extra || {});
          if (slipAuthToken) h['X-Slip-Auth'] = slipAuthToken;
          return h;
        }
        async function submitPasscode() {
          const input = document.getElementById('passcodeInput');
          const btn = document.getElementById('unlockBtn');
          const code = input.value.trim();
          const err = document.getElementById('passcodeError');
          err.textContent = '';
          if (btn) btn.disabled = true;
          try {
            const res = await fetch('/s/\(sessionToken)/auth', {
              method: 'POST',
              headers: { 'Content-Type': 'application/json' },
              body: JSON.stringify({ passcode: code })
            });
            if (res.ok) {
              const data = await res.json();
              slipAuthToken = data.authToken || '';
              const contentRes = await fetch('/s/\(sessionToken)/content', {
                headers: authHeaders()
              });
              if (contentRes.ok) {
                document.getElementById('cardsContainer').innerHTML = await contentRes.text();
              }
              document.getElementById('authOverlay').classList.add('hidden');
              document.getElementById('mainApp').classList.remove('hidden');
              document.querySelectorAll('img[data-src]').forEach(img => {
                img.src = img.dataset.src + (img.dataset.src.includes('?') ? '&' : '?') + 'auth=' + encodeURIComponent(slipAuthToken);
              });
              document.querySelectorAll('a[data-href]').forEach(a => {
                a.href = a.dataset.href + (a.dataset.href.includes('?') ? '&' : '?') + 'auth=' + encodeURIComponent(slipAuthToken);
              });
            } else if (res.status === 429) {
              err.textContent = 'Too many attempts. Please wait a minute.';
            } else {
              err.textContent = 'Incorrect passcode';
            }
          } catch (e) {
            err.textContent = 'Connection error. Please retry.';
          } finally {
            if (btn) btn.disabled = false;
          }
        }
        async function sendTextToMac() {
          const box = document.getElementById('sendTextInput');
          const status = document.getElementById('textStatus');
          const btn = document.getElementById('sendTextBtn');
          const text = box.value;
          if (!text.trim()) return;
          status.textContent = 'Sending...';
          if (btn) btn.disabled = true;
          try {
            const res = await fetch('/s/\(sessionToken)/upload/text', {
              method: 'POST',
              headers: authHeaders({ 'Content-Type': 'application/json' }),
              body: JSON.stringify({ text })
            });
            if (res.ok) {
              status.textContent = 'Sent to Mac clipboard!';
              box.value = '';
            } else {
              status.textContent = 'Failed to send (' + res.status + ')';
            }
          } catch (e) {
            status.textContent = 'Connection lost — please retry';
          } finally {
            if (btn) btn.disabled = false;
          }
        }
        async function sendFilesToMac() {
          const input = document.getElementById('fileInput');
          const status = document.getElementById('fileStatus');
          const btn = document.getElementById('sendFilesBtn');
          if (!input.files || !input.files.length) return;
          const maxBytes = \(maxUploadMB) * 1024 * 1024;
          let totalBytes = 0;
          const formData = new FormData();
          for (const f of input.files) {
            totalBytes += f.size;
            formData.append('files', f, f.name);
          }
          if (totalBytes > maxBytes) {
            status.textContent = 'Selected files exceed the \(maxUploadMB) MB limit.';
            return;
          }
          status.textContent = 'Uploading ' + input.files.length + ' file(s)...';
          if (btn) btn.disabled = true;
          try {
            const res = await fetch('/s/\(sessionToken)/upload/file', {
              method: 'POST',
              headers: authHeaders(),
              body: formData
            });
            if (res.ok) {
              status.textContent = 'Uploaded to Mac!';
              input.value = '';
            } else {
              status.textContent = 'Upload failed (' + res.status + ')';
            }
          } catch (e) {
            status.textContent = 'Connection lost — upload failed';
          } finally {
            if (btn) btn.disabled = false;
          }
        }
        </script>
        </body>
        </html>
        """
    }

    private static func buildPasscodeOverlay(sessionToken: String) -> String {
        """
        <div class="overlay" id="authOverlay">
          <form class="overlay-box" onsubmit="event.preventDefault(); submitPasscode();">
            <h2>Enter Passcode</h2>
            <p style="color:var(--sub);font-size:14px;">Enter the 4-digit code shown on your Mac</p>
            <input id="passcodeInput" type="tel" maxlength="8" placeholder="••••" autocomplete="off" />
            <button id="unlockBtn" type="submit" class="btn" style="width:100%;justify-content:center;">Unlock</button>
            <div class="status" id="passcodeError" style="color:#ff3b30;"></div>
          </form>
        </div>
        """
    }

    public static func renderCardsFragment(
        sessionToken: String,
        payload: LANSharedPayload,
        deferMediaSrc: Bool = false
    ) -> String {
        buildCardsHTML(sessionToken: sessionToken, payload: payload, deferMediaSrc: deferMediaSrc)
    }

    private static func isSafeHTTPURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return false
        }
        return true
    }

    private static func buildCardsHTML(
        sessionToken: String,
        payload: LANSharedPayload,
        deferMediaSrc: Bool = false
    ) -> String {
        var html = ""

        if let note = payload.stickyNote {
            let escapedRaw = escapeHTML(note.markdownContent)
            let renderedMD = simpleMarkdownToHTML(note.markdownContent)
            let plainText = escapeHTML(stripMarkdown(note.markdownContent))
            html += """
            <div class="card">
              <div class="card-head"><span>Sticky Note — \(escapeHTML(note.derivedTitle))</span><span>Markdown</span></div>
              <div class="md-body">\(renderedMD)</div>
              <textarea id="note-raw" class="hidden">\(escapedRaw)</textarea>
              <textarea id="note-plain" class="hidden">\(plainText)</textarea>
              <div class="btn-row">
                <button class="btn" onclick="copyFromId('note-raw', this)">Copy Markdown</button>
                <button class="btn btn-secondary" onclick="copyFromId('note-plain', this)">Copy Plain Text</button>
              </div>
            </div>
            """
        }

        var fileIndex = 0
        for (idx, item) in payload.items.enumerated() {
            let title = escapeHTML(item.displayTitle)
            switch item.type {
            case .text, .rtf, .color:
                let content = escapeHTML(item.plainText ?? "")
                html += """
                <div class="card">
                  <div class="card-head"><span>\(title)</span><span>\(escapeHTML(item.footerText))</span></div>
                  <pre id="item-\(idx)">\(content)</pre>
                  <div class="btn-row">
                    <button class="btn" onclick="copyFromId('item-\(idx)', this)">Copy Text</button>
                  </div>
                </div>
                """
            case .link:
                let rawURL = item.plainText ?? ""
                let urlStr = escapeHTML(rawURL)
                let linkTitle = escapeHTML(item.linkTitle ?? rawURL)
                let openLinkButton = isSafeHTTPURL(rawURL)
                    ? "<a class=\"btn\" href=\"\(urlStr)\" target=\"_blank\" rel=\"noopener noreferrer\">Open Link</a>"
                    : ""
                html += """
                <div class="card">
                  <div class="card-head"><span>Link</span><span>\(escapeHTML(item.footerText))</span></div>
                  <div style="font-weight:600;margin-bottom:4px;">\(linkTitle)</div>
                  <div id="item-\(idx)" style="font-size:13px;color:var(--sub);word-break:break-all;">\(urlStr)</div>
                  <div class="btn-row">
                    \(openLinkButton)
                    <button class="btn btn-secondary" onclick="copyFromId('item-\(idx)', this)">Copy URL</button>
                  </div>
                </div>
                """
            case .image:
                if let blobId = item.imageBlobId {
                    let src = "/s/\(sessionToken)/blob/\(blobId)"
                    let dl = "/s/\(sessionToken)/blob/\(blobId)?download=1"
                    let srcAttr = deferMediaSrc ? "" : "src=\"\(src)\" "
                    let hrefAttr = deferMediaSrc ? "" : "href=\"\(dl)\" "
                    html += """
                    <div class="card">
                      <div class="card-head"><span>Image</span><span>\(escapeHTML(item.footerText))</span></div>
                      <img class="preview" \(srcAttr)data-src="\(src)" alt="Shared image" />
                      <div class="btn-row">
                        <a class="btn" \(hrefAttr)data-href="\(dl)" download>Download Image</a>
                      </div>
                    </div>
                    """
                }
            case .file:
                var rows = ""
                for path in item.filePaths {
                    let name = escapeHTML((path as NSString).lastPathComponent)
                    let href = "/s/\(sessionToken)/file/\(fileIndex)"
                    let hrefAttr = deferMediaSrc ? "" : "href=\"\(href)\" "
                    fileIndex += 1
                    rows += """
                    <div style="display:flex;justify-content:space-between;align-items:center;padding:6px 0;border-bottom:1px solid var(--border);gap:8px;">
                      <span style="word-break:break-all;">\(name)</span>
                      <a class="btn" style="padding:6px 12px;font-size:13px;flex-shrink:0;white-space:nowrap;" \(hrefAttr)data-href="\(href)" download>Download</a>
                    </div>
                    """
                }
                html += """
                <div class="card">
                  <div class="card-head"><span>Files</span><span>\(escapeHTML(item.footerText))</span></div>
                  \(rows)
                </div>
                """
            }
        }

        if html.isEmpty {
            html = """
            <div class="card">
              <div class="card-head"><span>Quick Receive Mode</span><span>Ready</span></div>
              <p style="margin:0;color:var(--sub);font-size:14px;">Send text, links, photos, or files below to your Mac.</p>
            </div>
            """
        }
        return html
    }

    private static func buildUploadSection(sessionToken: String, maxUploadMB: Int) -> String {
        """
        <div class="card">
          <div class="card-head"><span>Send to Mac</span><span>Max \(maxUploadMB) MB</span></div>
          <textarea id="sendTextInput" placeholder="Paste or type text / URL to send to Mac..."></textarea>
          <div class="btn-row">
            <button id="sendTextBtn" class="btn" onclick="sendTextToMac()">Send Text to Mac</button>
          </div>
          <div class="status" id="textStatus"></div>
          <hr style="border:none;border-top:1px solid var(--border);margin:14px 0;">
          <input type="file" id="fileInput" multiple style="width:100%;margin-bottom:8px;" />
          <div class="btn-row">
            <button id="sendFilesBtn" class="btn btn-secondary" onclick="sendFilesToMac()">Upload Photos / Files</button>
          </div>
          <div class="status" id="fileStatus"></div>
        </div>
        """
    }

    public static func escapeHTML(_ str: String) -> String {
        str.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func simpleMarkdownToHTML(_ md: String) -> String {
        var out: [String] = []
        var inCode = false
        for line in md.components(separatedBy: .newlines) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                out.append(inCode ? "</code></pre>" : "<pre><code>")
                inCode.toggle()
                continue
            }
            if inCode {
                out.append(escapeHTML(line))
                continue
            }
            let escaped = escapeHTML(line)
            if escaped.hasPrefix("### ") {
                out.append("<h3>\(escaped.dropFirst(4))</h3>")
            } else if escaped.hasPrefix("## ") {
                out.append("<h2>\(escaped.dropFirst(3))</h2>")
            } else if escaped.hasPrefix("# ") {
                out.append("<h1>\(escaped.dropFirst(2))</h1>")
            } else if escaped.hasPrefix("&gt; ") {
                out.append("<blockquote>\(escaped.dropFirst(5))</blockquote>")
            } else if escaped.hasPrefix("- [x] ") || escaped.hasPrefix("- [X] ") {
                out.append("<div>☑ <s>\(escaped.dropFirst(6))</s></div>")
            } else if escaped.hasPrefix("- [ ] ") {
                out.append("<div>☐ \(escaped.dropFirst(6))</div>")
            } else if escaped.hasPrefix("- ") || escaped.hasPrefix("* ") {
                out.append("<div>• \(escaped.dropFirst(2))</div>")
            } else if escaped.trimmingCharacters(in: .whitespaces).isEmpty {
                out.append("<br/>")
            } else {
                out.append("<p style=\"margin:4px 0;\">\(escaped)</p>")
            }
        }
        if inCode { out.append("</code></pre>") }
        return out.joined(separator: "\n")
    }

    private static func stripMarkdown(_ md: String) -> String {
        md.replacingOccurrences(of: #"(?m)^#+\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*(.*?)\*\*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
    }
}
