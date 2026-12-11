import AppKit
import Combine
import Foundation

public struct SemanticVersion: Comparable, Equatable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        // Strip build metadata (+...)
        let withoutBuild = trimmed.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        let hyphenParts = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let corePart = String(hyphenParts[0])
        let prePart: String? = hyphenParts.count > 1 && !hyphenParts[1].isEmpty ? String(hyphenParts[1]) : nil

        let numericComponents = corePart.split(separator: ".")
        guard !numericComponents.isEmpty, numericComponents.count <= 3 else { return nil }
        var nums: [Int] = []
        for comp in numericComponents {
            guard let value = Int(comp), value >= 0 else { return nil }
            nums.append(value)
        }
        self.major = nums[0]
        self.minor = nums.count > 1 ? nums[1] : 0
        self.patch = nums.count > 2 ? nums[2] : 0
        self.prerelease = prePart
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (_?, nil):
            // Prerelease is older than stable release (e.g. 1.0.0-rc.1 < 1.0.0)
            return true
        case (nil, _?):
            return false
        case (let l?, let r?):
            return l.localizedStandardCompare(r) == .orderedAscending
        }
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let version: String
    public let name: String
    public let notes: String
    public let htmlURL: URL
    public let downloadURL: URL?
    public let publishedAt: String?

    public init(
        tagName: String,
        version: String,
        name: String,
        notes: String,
        htmlURL: URL,
        downloadURL: URL?,
        publishedAt: String?
    ) {
        self.tagName = tagName
        self.version = version
        self.name = name
        self.notes = notes
        self.htmlURL = htmlURL
        self.downloadURL = downloadURL
        self.publishedAt = publishedAt
    }
}

public enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case updateAvailable(ReleaseInfo)
    case error(String)
}

public enum UpdateCheckerError: LocalizedError {
    case invalidRepository
    case noReleasePublished
    case httpError(Int)
    case invalidPayload

    public var errorDescription: String? {
        switch self {
        case .invalidRepository:
            return L10n.t("update.err_invalid_repo")
        case .noReleasePublished:
            return L10n.t("update.err_no_release")
        case .httpError(let code):
            return "\(L10n.t("update.err_http")) (\(code))"
        case .invalidPayload:
            return L10n.t("update.err_invalid_payload")
        }
    }
}

private struct GitHubReleaseResponse: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let name: String?
    let body: String?
    let htmlURL: String
    let publishedAt: String?
    let draft: Bool?
    let prerelease: Bool?
    let assets: [Asset]?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case draft
        case prerelease
        case assets
    }
}

public final class UpdateChecker: ObservableObject {
    public static let defaultRepository = "shy1118999/slip"
    public static let defaultCheckInterval: TimeInterval = 86_400

    public let repository: String
    public let currentVersion: String

    private let settings: SlipSettings
    private let session: URLSession
    private var isCheckingInFlight = false

    @Published public private(set) var state: UpdateState = .idle
    @Published public private(set) var availableRelease: ReleaseInfo?
    @Published public private(set) var lastCheckedAt: Date?

    public var hasUpdateAvailable: Bool {
        availableRelease != nil
    }

    public var repositoryPageURL: URL {
        URL(string: "https://github.com/\(repository)")!
    }

    public var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases")!
    }

    public init(
        settings: SlipSettings = .shared,
        repository: String? = nil,
        currentVersion: String? = nil,
        session: URLSession? = nil
    ) {
        let infoRepo = (Bundle.main.object(forInfoDictionaryKey: "SlipGitHubRepository") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.repository = (repository?.isEmpty == false ? repository! : nil)
            ?? (infoRepo?.isEmpty == false ? infoRepo! : nil)
            ?? Self.defaultRepository

        let bundleVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.currentVersion = (currentVersion?.isEmpty == false ? currentVersion! : nil)
            ?? (bundleVersion?.isEmpty == false ? bundleVersion! : nil)
            ?? "1.0.0"

        self.settings = settings
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 20
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config)
        }

        if settings.lastUpdateCheckTimestamp > 0 {
            self.lastCheckedAt = Date(timeIntervalSince1970: settings.lastUpdateCheckTimestamp)
        }
    }

    public static func normalizeVersion(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        return trimmed
    }

    public static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        guard let lhs = SemanticVersion(parsing: candidate),
              let rhs = SemanticVersion(parsing: current) else {
            return normalizeVersion(candidate).localizedStandardCompare(normalizeVersion(current)) == .orderedDescending
        }
        return lhs > rhs
    }

    public static func shouldPerformAutomaticCheck(
        autoCheckEnabled: Bool,
        lastCheckTimestamp: TimeInterval,
        now: TimeInterval = Date().timeIntervalSince1970,
        interval: TimeInterval = defaultCheckInterval
    ) -> Bool {
        guard autoCheckEnabled else { return false }
        if lastCheckTimestamp <= 0 { return true }
        return (now - lastCheckTimestamp) >= interval
    }

    public static func parseLatestRelease(from data: Data) throws -> ReleaseInfo {
        let decoded: GitHubReleaseResponse
        do {
            decoded = try JSONDecoder().decode(GitHubReleaseResponse.self, from: data)
        } catch {
            throw UpdateCheckerError.invalidPayload
        }

        guard let htmlURL = URL(string: decoded.htmlURL) else {
            throw UpdateCheckerError.invalidPayload
        }

        let version = normalizeVersion(decoded.tagName)
        guard !version.isEmpty else {
            throw UpdateCheckerError.invalidPayload
        }

        let downloadURL = selectPreferredAssetURL(from: decoded.assets ?? [])
        let title = (decoded.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? decoded.tagName
        let notes = decoded.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return ReleaseInfo(
            tagName: decoded.tagName,
            version: version,
            name: title,
            notes: notes,
            htmlURL: htmlURL,
            downloadURL: downloadURL,
            publishedAt: decoded.publishedAt
        )
    }

    private static func selectPreferredAssetURL(from assets: [GitHubReleaseResponse.Asset]) -> URL? {
        let preferredExtensions = [".dmg", ".zip", ".pkg"]
        for ext in preferredExtensions {
            if let match = assets.first(where: { $0.name.lowercased().hasSuffix(ext) }),
               let url = URL(string: match.browserDownloadURL) {
                return url
            }
        }
        return nil
    }

    public func scheduleAutomaticCheckIfNeeded(delaySeconds: TimeInterval = 5.0) {
        guard Self.shouldPerformAutomaticCheck(
            autoCheckEnabled: settings.autoCheckUpdates,
            lastCheckTimestamp: settings.lastUpdateCheckTimestamp
        ) else {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds) { [weak self] in
            guard let self else { return }
            self.checkForUpdates(manual: false) { [weak self] result in
                if case .updateAvailable(let release) = result {
                    self?.presentUpdateAlert(for: release)
                }
            }
        }
    }

    public func checkForUpdates(manual: Bool, completion: ((UpdateState) -> Void)? = nil) {
        if !manual {
            guard Self.shouldPerformAutomaticCheck(
                autoCheckEnabled: settings.autoCheckUpdates,
                lastCheckTimestamp: settings.lastUpdateCheckTimestamp
            ) else {
                completion?(state)
                return
            }
        }

        guard !isCheckingInFlight else {
            completion?(state)
            return
        }

        guard let apiURL = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            let errState = UpdateState.error(UpdateCheckerError.invalidRepository.localizedDescription)
            DispatchQueue.main.async {
                self.state = errState
                completion?(errState)
            }
            return
        }

        isCheckingInFlight = true
        DispatchQueue.main.async {
            self.state = .checking
        }

        var request = URLRequest(url: apiURL)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Slip/\(currentVersion) (macOS)", forHTTPHeaderField: "User-Agent")

        let task = session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }

            let finalState: UpdateState
            var detectedRelease: ReleaseInfo?

            if let error {
                finalState = .error(error.localizedDescription)
            } else if let http = response as? HTTPURLResponse {
                if http.statusCode == 404 {
                    finalState = manual ? .upToDate(currentVersion: self.currentVersion) : .idle
                } else if (200...299).contains(http.statusCode), let data {
                    do {
                        let release = try Self.parseLatestRelease(from: data)
                        if Self.isNewerVersion(release.version, than: self.currentVersion) {
                            if !manual && self.settings.skippedUpdateVersion == release.version {
                                finalState = .idle
                            } else {
                                detectedRelease = release
                                finalState = .updateAvailable(release)
                            }
                        } else {
                            finalState = .upToDate(currentVersion: self.currentVersion)
                        }
                    } catch {
                        finalState = .error(error.localizedDescription)
                    }
                } else {
                    finalState = .error(UpdateCheckerError.httpError(http.statusCode).localizedDescription)
                }
            } else {
                finalState = .error(UpdateCheckerError.invalidPayload.localizedDescription)
            }

            DispatchQueue.main.async {
                self.isCheckingInFlight = false
                let now = Date()
                if case .error = finalState {
                    // Don't overwrite lastCheckedAt on network failure
                } else {
                    self.lastCheckedAt = now
                    self.settings.lastUpdateCheckTimestamp = now.timeIntervalSince1970
                }
                self.availableRelease = detectedRelease
                self.state = finalState
                completion?(finalState)
            }
        }
        task.resume()
    }

    public func openDownload(for release: ReleaseInfo) {
        NSWorkspace.shared.open(release.downloadURL ?? release.htmlURL)
    }

    public func openReleasePage(for release: ReleaseInfo) {
        NSWorkspace.shared.open(release.htmlURL)
    }

    public func skipVersion(_ version: String) {
        settings.skippedUpdateVersion = version
        if availableRelease?.version == version {
            availableRelease = nil
            state = .idle
        }
    }

    public func checkManuallyWithAlert() {
        checkForUpdates(manual: true) { [weak self] result in
            self?.presentManualCheckResult(result)
        }
    }

    public func presentManualCheckResult(_ result: UpdateState) {
        switch result {
        case .updateAvailable(let release):
            presentUpdateAlert(for: release)
        case .upToDate(let current):
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L10n.t("update.up_to_date_title")
            alert.informativeText = String(format: L10n.t("update.up_to_date_msg"), current)
            alert.addButton(withTitle: L10n.t("action.ok"))
            alert.runModal()
        case .error(let message):
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = L10n.t("update.failed_title")
            alert.informativeText = message
            alert.addButton(withTitle: L10n.t("action.ok"))
            alert.addButton(withTitle: L10n.t("update.open_releases"))
            if alert.runModal() == .alertSecondButtonReturn {
                NSWorkspace.shared.open(releasesPageURL)
            }
        case .idle, .checking:
            break
        }
    }

    public func presentUpdateAlert(for release: ReleaseInfo) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = String(format: L10n.t("update.available_title"), release.version)

        var details = String(format: L10n.t("update.available_msg"), release.version, currentVersion)
        if !release.notes.isEmpty {
            let trimmedNotes = release.notes.count > 600
                ? String(release.notes.prefix(600)) + "…"
                : release.notes
            details += "\n\n\(trimmedNotes)"
        }
        alert.informativeText = details
        alert.addButton(withTitle: L10n.t("update.download"))
        alert.addButton(withTitle: L10n.t("update.view_release"))
        alert.addButton(withTitle: L10n.t("update.skip_version"))
        alert.addButton(withTitle: L10n.t("update.later"))

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            openDownload(for: release)
        case .alertSecondButtonReturn:
            openReleasePage(for: release)
        case .alertThirdButtonReturn:
            skipVersion(release.version)
        default:
            break
        }
    }
}
