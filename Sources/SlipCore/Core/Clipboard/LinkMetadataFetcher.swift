import Foundation

public struct LinkMetadataResult: Sendable {
    public let title: String?
    public let description: String?
    public let faviconBlob: BlobRecord?
    public let thumbBlob: BlobRecord?
}

public final class LinkMetadataFetcher: @unchecked Sendable {
    private let session: URLSession

    private static let sensitiveQueryKeys: Set<String> = [
        "token", "key", "apikey", "api_key", "secret", "auth",
        "signature", "sig", "password", "passwd", "access_token",
        "refresh_token", "session", "session_id", "jwt", "bearer"
    ]

    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: SafeRedirectDelegate(), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    private final class SafeRedirectDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            if let nextURL = request.url, LinkMetadataFetcher.isSafeToFetch(url: nextURL) {
                completionHandler(request)
            } else {
                completionHandler(nil)
            }
        }
    }

    /// SSRF and privacy protection: rejects localhost, private IP ranges, and sensitive query parameters.
    public static func isSafeToFetch(url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
              let rawHost = url.host?.lowercased(), !rawHost.isEmpty else {
            return false
        }

        // Strip brackets from IPv6 hosts
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))

        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "0.0.0.0" {
            return false
        }
        if host.hasSuffix(".local") || host.hasSuffix(".internal") || host.hasSuffix(".localhost") {
            return false
        }
        if isPrivateIPv4(host) || isPrivateIPv6(host) {
            return false
        }

        // Reject URLs containing obvious credentials or sensitive query params
        if url.user != nil || url.password != nil {
            return false
        }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let queryItems = components.queryItems {
            for item in queryItems {
                let lowerKey = item.name.lowercased()
                if sensitiveQueryKeys.contains(lowerKey) ||
                    lowerKey.contains("token") ||
                    lowerKey.contains("secret") ||
                    lowerKey.contains("signature") {
                    return false
                }
            }
        }
        return true
    }

    private static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4, parts.allSatisfy({ $0 >= 0 && $0 <= 255 }) else { return false }
        let a = parts[0], b = parts[1]
        if a == 10 { return true }                       // 10.0.0.0/8
        if a == 127 { return true }                      // 127.0.0.0/8
        if a == 0 { return true }                        // 0.0.0.0/8
        if a == 169 && b == 254 { return true }          // 169.254.0.0/16
        if a == 100 && (b & 0xC0) == 64 { return true }  // 100.64.0.0/10 (CGNAT / Tailscale)
        if a == 172 && (16...31).contains(b) { return true } // 172.16.0.0/12
        if a == 192 && b == 168 { return true }          // 192.168.0.0/16
        return false
    }

    private static func isPrivateIPv6(_ host: String) -> Bool {
        guard host.contains(":") else { return false }
        if host == "::1" || host == "::" { return true }
        if host.hasPrefix("fe80:") || host.hasPrefix("fc") || host.hasPrefix("fd") { return true }
        if host.hasPrefix("::ffff:") {
            let mapped = String(host.dropFirst("::ffff:".count))
            return isPrivateIPv4(mapped) || mapped == "127.0.0.1"
        }
        return false
    }

    public func fetchMetadata(for urlString: String, blobStorage: BlobStorage) async -> LinkMetadataResult? {
        guard let url = URL(string: urlString), Self.isSafeToFetch(url: url) else {
            return nil
        }

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) Slip/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        guard let (limitedData, httpResponse) = await fetchBoundedData(for: request, maxBytes: 256 * 1024),
              (200..<300).contains(httpResponse.statusCode) else {
            return nil
        }

        // Verify final redirected URL is still safe
        let baseURL = httpResponse.url ?? url
        if !Self.isSafeToFetch(url: baseURL) {
            return nil
        }

        guard let html = String(data: limitedData, encoding: .utf8)
                ?? String(data: limitedData, encoding: .isoLatin1) else {
            return nil
        }

        let ogTitle = extractMetaContent(in: html, property: "og:title")
        let htmlTitle = extractHTMLTitle(in: html)
        let title = (ogTitle?.isEmpty == false ? ogTitle : htmlTitle).map(decodeHTMLEntities)

        let ogDesc = extractMetaContent(in: html, property: "og:description")
            ?? extractMetaContent(in: html, name: "description")
        let description = ogDesc.map(decodeHTMLEntities)

        var thumbBlob: BlobRecord?
        if let ogImageRaw = extractMetaContent(in: html, property: "og:image"),
           let ogImageURL = URL(string: ogImageRaw, relativeTo: baseURL)?.absoluteURL,
           Self.isSafeToFetch(url: ogImageURL) {
            if let imgData = await downloadSmallAsset(from: ogImageURL, maxBytes: 4 * 1024 * 1024) {
                let hash = BlobStorage.sha256Hex(imgData)
                thumbBlob = blobStorage.saveThumbnail(for: imgData, sourceHash: hash)
            }
        }

        var faviconBlob: BlobRecord?
        let faviconURL = extractFaviconURL(in: html, baseURL: baseURL)
            ?? URL(string: "/favicon.ico", relativeTo: baseURL)?.absoluteURL
        if let faviconURL, Self.isSafeToFetch(url: faviconURL),
           let iconData = await downloadSmallAsset(from: faviconURL, maxBytes: 256 * 1024) {
            faviconBlob = try? blobStorage.saveBlob(data: iconData, mimeType: "image/x-icon", fileExtension: "ico")
        }

        if title == nil && description == nil && thumbBlob == nil && faviconBlob == nil {
            return nil
        }
        return LinkMetadataResult(
            title: title,
            description: description,
            faviconBlob: faviconBlob,
            thumbBlob: thumbBlob
        )
    }

    private func fetchBoundedData(for request: URLRequest, maxBytes: Int, rejectIfExceeded: Bool = false) async -> (Data, HTTPURLResponse)? {
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse else {
            return nil
        }
        if let expectedLen = Int(http.value(forHTTPHeaderField: "Content-Length") ?? ""),
           rejectIfExceeded, expectedLen > maxBytes {
            return nil
        }
        var data = Data()
        data.reserveCapacity(min(maxBytes, 32 * 1024))
        do {
            for try await byte in bytes {
                if data.count >= maxBytes {
                    if rejectIfExceeded { return nil }
                    break
                }
                data.append(byte)
            }
        } catch {
            if rejectIfExceeded || data.isEmpty { return nil }
        }
        return (data, http)
    }

    private func downloadSmallAsset(from url: URL, maxBytes: Int) async -> Data? {
        guard Self.isSafeToFetch(url: url) else { return nil }
        let request = URLRequest(url: url)
        guard let (data, http) = await fetchBoundedData(for: request, maxBytes: maxBytes, rejectIfExceeded: true),
              (200..<300).contains(http.statusCode),
              let finalURL = http.url, Self.isSafeToFetch(url: finalURL),
              !data.isEmpty, data.count <= maxBytes else {
            return nil
        }
        return data
    }

    private func extractHTMLTitle(in html: String) -> String? {
        let pattern = #"<title[^>]*>(.*?)</title>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            return nil
        }
        let value = String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private func extractMetaContent(in html: String, property: String) -> String? {
        let patterns = [
            #"<meta[^>]+property\s*=\s*["']\#(property)["'][^>]+content\s*=\s*["']([^"']+)["']"#,
            #"<meta[^>]+content\s*=\s*["']([^"']+)["'][^>]+property\s*=\s*["']\#(property)["']"#
        ]
        return firstRegexCapture(in: html, patterns: patterns)
    }

    private func extractMetaContent(in html: String, name: String) -> String? {
        let patterns = [
            #"<meta[^>]+name\s*=\s*["']\#(name)["'][^>]+content\s*=\s*["']([^"']+)["']"#,
            #"<meta[^>]+content\s*=\s*["']([^"']+)["'][^>]+name\s*=\s*["']\#(name)["']"#
        ]
        return firstRegexCapture(in: html, patterns: patterns)
    }

    private func extractFaviconURL(in html: String, baseURL: URL) -> URL? {
        let patterns = [
            #"<link[^>]+rel\s*=\s*["'](?:shortcut\s+)?icon["'][^>]+href\s*=\s*["']([^"']+)["']"#,
            #"<link[^>]+href\s*=\s*["']([^"']+)["'][^>]+rel\s*=\s*["'](?:shortcut\s+)?icon["']"#
        ]
        guard let href = firstRegexCapture(in: html, patterns: patterns) else { return nil }
        return URL(string: href, relativeTo: baseURL)?.absoluteURL
    }

    private func firstRegexCapture(in html: String, patterns: [String]) -> String? {
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               let range = Range(match.range(at: 1), in: html) {
                let result = String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !result.isEmpty { return result }
            }
        }
        return nil
    }

    private func decodeHTMLEntities(_ str: String) -> String {
        str.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }
}
