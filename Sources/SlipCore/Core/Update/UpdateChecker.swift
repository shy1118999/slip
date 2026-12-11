import AppKit
import Combine
import Foundation
import SwiftUI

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
    case downloading(release: ReleaseInfo, progress: Double)
    case installing(release: ReleaseInfo)
    case error(String)

    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing:
            return true
        default:
            return false
        }
    }
}

public enum UpdateCheckerError: LocalizedError {
    case invalidRepository
    case noReleasePublished
    case httpError(Int)
    case invalidPayload
    case downloadFailed(String)
    case extractionFailed
    case appBundleNotFound
    case signatureVerificationFailed
    case bundleIdentifierMismatch(expected: String, actual: String)
    case teamIdentifierMismatch(expected: String, actual: String)
    case installLaunchFailed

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
        case .downloadFailed(let detail):
            return "\(L10n.t("update.err_download")): \(detail)"
        case .extractionFailed:
            return L10n.t("update.err_extract")
        case .appBundleNotFound:
            return L10n.t("update.err_no_app")
        case .signatureVerificationFailed:
            return L10n.t("update.err_signature")
        case .bundleIdentifierMismatch:
            return L10n.t("update.err_bundle_id")
        case .teamIdentifierMismatch:
            return L10n.t("update.err_team_id")
        case .installLaunchFailed:
            return L10n.t("update.err_install")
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

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let onProgress: (Double) -> Void
    let onFinished: (Result<URL, Error>) -> Void

    init(
        onProgress: @escaping (Double) -> Void,
        onFinished: @escaping (Result<URL, Error>) -> Void
    ) {
        self.onProgress = onProgress
        self.onFinished = onFinished
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(max(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite), 0.0), 1.0)
        onProgress(ratio)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            onFinished(.failure(UpdateCheckerError.httpError(http.statusCode)))
            return
        }
        // Move immediately out of URLSession's ephemeral temp location before returning
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("slip-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let dest = stagingDir.appendingPathComponent("update.zip")
            try FileManager.default.moveItem(at: location, to: dest)
            onFinished(.success(dest))
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            onFinished(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            onFinished(.failure(error))
        }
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
    private var activeDownloadSession: URLSession?
    private var activeDownloadTask: URLSessionDownloadTask?
    private var progressWindow: NSWindow?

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

    public var supportsInAppInstall: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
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
        // Prefer .zip first because in-app self-update extracts .zip archives directly with ditto
        let preferredExtensions = [".zip", ".dmg", ".pkg"]
        for ext in preferredExtensions {
            if let match = assets.first(where: { $0.name.lowercased().hasSuffix(ext) }),
               let url = URL(string: match.browserDownloadURL) {
                return url
            }
        }
        return nil
    }

    public static func parseTeamIdentifier(fromCodesignOutput output: String) -> String? {
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("TeamIdentifier=") {
                let value = String(trimmed.dropFirst("TeamIdentifier=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty && value.lowercased() != "not set" {
                    return value
                }
            }
        }
        return nil
    }

    public static func buildSwapAndRelaunchScript(
        pid: Int32,
        newAppPath: String,
        targetAppPath: String,
        stagingDirPath: String
    ) -> String {
        let qNew = shellQuoted(newAppPath)
        let qTarget = shellQuoted(targetAppPath)
        let qBackup = shellQuoted(targetAppPath + ".update-backup")
        let qStaging = shellQuoted(stagingDirPath)
        return """
        #!/bin/sh
        PID=\(pid)
        i=0
        while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 100 ]; do
            sleep 0.1
            i=$((i + 1))
        done
        rm -rf \(qBackup)
        if [ -d \(qTarget) ]; then
            mv \(qTarget) \(qBackup) || exit 1
        fi
        if mv \(qNew) \(qTarget); then
            rm -rf \(qBackup)
            rm -rf \(qStaging)
            open -n \(qTarget)
        else
            if [ -d \(qBackup) ]; then
                mv \(qBackup) \(qTarget)
            fi
            rm -rf \(qStaging)
            exit 1
        fi
        """
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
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

        guard !isCheckingInFlight, !state.isBusy else {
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

    /// Downloads the release `.zip` inside the app, verifies signature & identity, swaps the bundle atomically, and relaunches.
    public func installUpdate(for release: ReleaseInfo, showProgressWindow: Bool = false) {
        guard let downloadURL = release.downloadURL,
              downloadURL.pathExtension.lowercased() == "zip",
              supportsInAppInstall else {
            openDownload(for: release)
            return
        }

        cancelDownload()
        state = .downloading(release: release, progress: 0)
        if showProgressWindow {
            presentProgressWindow()
        }

        let delegate = UpdateDownloadDelegate(
            onProgress: { [weak self] progress in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if case .downloading = self.state {
                        self.state = .downloading(release: release, progress: progress)
                    }
                }
            },
            onFinished: { [weak self] result in
                guard let self else { return }
                DispatchQueue.main.async {
                    self.activeDownloadTask = nil
                    self.activeDownloadSession?.finishTasksAndInvalidate()
                    self.activeDownloadSession = nil
                }

                switch result {
                case .failure(let error):
                    let nsError = error as NSError
                    if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                        DispatchQueue.main.async {
                            self.dismissProgressWindow()
                            self.state = .updateAvailable(release)
                        }
                        return
                    }
                    DispatchQueue.main.async {
                        self.dismissProgressWindow()
                        self.state = .error(UpdateCheckerError.downloadFailed(error.localizedDescription).localizedDescription)
                        if showProgressWindow {
                            self.presentManualCheckResult(self.state)
                        }
                    }

                case .success(let zipURL):
                    DispatchQueue.main.async {
                        self.state = .installing(release: release)
                    }
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            try self.extractVerifyAndRelaunch(zipURL: zipURL)
                        } catch {
                            let stagingDir = zipURL.deletingLastPathComponent()
                            try? FileManager.default.removeItem(at: stagingDir)
                            DispatchQueue.main.async {
                                self.dismissProgressWindow()
                                self.state = .error(error.localizedDescription)
                                if showProgressWindow {
                                    self.presentManualCheckResult(self.state)
                                }
                            }
                        }
                    }
                }
            }
        )

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let downloadSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: downloadURL)
        request.setValue("Slip/\(currentVersion) (macOS)", forHTTPHeaderField: "User-Agent")

        let task = downloadSession.downloadTask(with: request)
        self.activeDownloadSession = downloadSession
        self.activeDownloadTask = task
        task.resume()
    }

    public func cancelDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
        activeDownloadSession?.invalidateAndCancel()
        activeDownloadSession = nil
        dismissProgressWindow()
        if let release = availableRelease, case .downloading = state {
            state = .updateAvailable(release)
        }
    }

    private func extractVerifyAndRelaunch(zipURL: URL) throws {
        let stagingDir = zipURL.deletingLastPathComponent()
        let extractDir = stagingDir.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        // 1. Extract zip with ditto (preserves macOS symlinks, resource forks, and code signatures)
        let dittoResult = try runTool("/usr/bin/ditto", arguments: ["-x", "-k", zipURL.path, extractDir.path])
        guard dittoResult.exitCode == 0 else {
            throw UpdateCheckerError.extractionFailed
        }

        // 2. Find extracted .app bundle
        let contents = try FileManager.default.contentsOfDirectory(
            at: extractDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        guard let newAppURL = contents.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            throw UpdateCheckerError.appBundleNotFound
        }

        // Strip quarantine attribute if any
        _ = try? runTool("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", newAppURL.path])

        // 3. Verify code signature integrity
        let verifyResult = try runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", newAppURL.path])
        guard verifyResult.exitCode == 0 else {
            throw UpdateCheckerError.signatureVerificationFailed
        }

        // 4. Verify CFBundleIdentifier matches running app
        let currentAppURL = Bundle.main.bundleURL
        let expectedBundleId = Bundle.main.bundleIdentifier ?? "com.opopai.slip"
        let actualBundleId = Bundle(url: newAppURL)?.bundleIdentifier ?? ""
        guard actualBundleId == expectedBundleId else {
            throw UpdateCheckerError.bundleIdentifierMismatch(expected: expectedBundleId, actual: actualBundleId)
        }

        // 5. Verify TeamIdentifier matches when running app has a Developer ID signature
        if let currentTeam = readTeamIdentifier(for: currentAppURL) {
            let newTeam = readTeamIdentifier(for: newAppURL) ?? ""
            guard newTeam == currentTeam else {
                throw UpdateCheckerError.teamIdentifierMismatch(expected: currentTeam, actual: newTeam)
            }
        }

        // 6. Check write permission on parent directory (e.g. /Applications)
        let targetParent = currentAppURL.deletingLastPathComponent()
        if !FileManager.default.isWritableFile(atPath: targetParent.path) {
            // Non-admin user without write access to /Applications: reveal extracted app in Finder
            DispatchQueue.main.async {
                self.dismissProgressWindow()
                NSWorkspace.shared.activateFileViewerSelecting([newAppURL])
                if let release = self.availableRelease {
                    self.state = .updateAvailable(release)
                }
            }
            return
        }

        // 7. Write & launch detached swap-and-relaunch script, then terminate current app
        let scriptText = Self.buildSwapAndRelaunchScript(
            pid: ProcessInfo.processInfo.processIdentifier,
            newAppPath: newAppURL.path,
            targetAppPath: currentAppURL.path,
            stagingDirPath: stagingDir.path
        )
        let scriptURL = stagingDir.appendingPathComponent("apply-update.sh")
        try scriptText.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [scriptURL.path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
        } catch {
            throw UpdateCheckerError.installLaunchFailed
        }

        DispatchQueue.main.async {
            self.dismissProgressWindow()
            NSApp.terminate(nil)
        }
    }

    private func readTeamIdentifier(for appURL: URL) -> String? {
        guard let result = try? runTool("/usr/bin/codesign", arguments: ["-dv", appURL.path]) else {
            return nil
        }
        return Self.parseTeamIdentifier(fromCodesignOutput: result.output)
    }

    private func runTool(_ path: String, arguments: [String]) throws -> (exitCode: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        return (process.terminationStatus, output)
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
        case .idle, .checking, .downloading, .installing:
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

        let canAutoInstall = supportsInAppInstall && release.downloadURL?.pathExtension.lowercased() == "zip"
        alert.addButton(withTitle: canAutoInstall ? L10n.t("update.install_relaunch") : L10n.t("update.download"))
        alert.addButton(withTitle: L10n.t("update.view_release"))
        alert.addButton(withTitle: L10n.t("update.skip_version"))
        alert.addButton(withTitle: L10n.t("update.later"))

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            if canAutoInstall {
                installUpdate(for: release, showProgressWindow: true)
            } else {
                openDownload(for: release)
            }
        case .alertSecondButtonReturn:
            openReleasePage(for: release)
        case .alertThirdButtonReturn:
            skipVersion(release.version)
        default:
            break
        }
    }

    private func presentProgressWindow() {
        if progressWindow == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 152),
                styleMask: [.titled, .closable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            win.title = L10n.t("update.section")
            win.titleVisibility = .hidden
            win.titlebarAppearsTransparent = true
            win.isOpaque = false
            win.backgroundColor = .clear
            win.isMovableByWindowBackground = true
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: UpdateProgressView(checker: self))
            win.center()
            progressWindow = win
        }
        LiquidGlassWindowStyler.bringToFront(progressWindow, isStandardWindow: true)
    }

    private func dismissProgressWindow() {
        guard let win = progressWindow else { return }
        win.orderOut(nil)
        LiquidGlassWindowStyler.handleStandardWindowClosed(win)
    }
}

private struct UpdateProgressView: View {
    @ObservedObject var checker: UpdateChecker
    @ObservedObject private var l10n = L10n.shared

    var body: some View {
        ZStack {
            LiquidGlassBackdrop(material: .popover, cornerRadius: 16, showBorder: true)

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    if let appIcon = Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage {
                        Image(nsImage: appIcon)
                            .resizable()
                            .frame(width: 32, height: 32)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(titleText)
                            .font(.system(size: 14, weight: .semibold))
                        Text(subtitleText)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }

                switch checker.state {
                case .downloading(_, let progress):
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                case .installing:
                    ProgressView()
                        .progressViewStyle(.linear)
                default:
                    ProgressView()
                        .progressViewStyle(.linear)
                }

                HStack {
                    Spacer()
                    if case .downloading = checker.state {
                        Button(l10n.string(for: "action.cancel")) {
                            checker.cancelDownload()
                        }
                    }
                }
            }
            .padding(20)
        }
        .frame(width: 380, height: 152)
    }

    private var titleText: String {
        switch checker.state {
        case .downloading(let release, _):
            return String(format: l10n.string(for: "update.downloading_title"), release.version)
        case .installing(let release):
            return String(format: l10n.string(for: "update.installing_title"), release.version)
        default:
            return l10n.string(for: "update.section")
        }
    }

    private var subtitleText: String {
        switch checker.state {
        case .downloading(_, let progress):
            return String(format: l10n.string(for: "update.downloading_pct"), Int(round(progress * 100)))
        case .installing:
            return l10n.string(for: "update.installing_msg")
        default:
            return ""
        }
    }
}
