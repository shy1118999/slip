import Foundation
import Combine

public enum RetentionPeriod: String, CaseIterable, Codable, Identifiable, Sendable {
    case oneDay
    case oneWeek
    case oneMonth
    case oneYear
    case forever

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .oneDay: return L10n.t("retention.oneDay")
        case .oneWeek: return L10n.t("retention.oneWeek")
        case .oneMonth: return L10n.t("retention.oneMonth")
        case .oneYear: return L10n.t("retention.oneYear")
        case .forever: return L10n.t("retention.forever")
        }
    }

    public var durationSeconds: TimeInterval? {
        switch self {
        case .oneDay: return 86_400
        case .oneWeek: return 86_400 * 7
        case .oneMonth: return 86_400 * 30
        case .oneYear: return 86_400 * 365
        case .forever: return nil
        }
    }
}

public enum LANAutoClosePolicy: String, CaseIterable, Codable, Identifiable, Sendable {
    case onWindowClose
    case fiveMinutes
    case fifteenMinutes
    case thirtyMinutes

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .onWindowClose: return L10n.t("lan.close.onWindowClose")
        case .fiveMinutes: return L10n.t("lan.close.fiveMinutes")
        case .fifteenMinutes: return L10n.t("lan.close.fifteenMinutes")
        case .thirtyMinutes: return L10n.t("lan.close.thirtyMinutes")
        }
    }

    public var timeoutSeconds: TimeInterval? {
        switch self {
        case .onWindowClose: return nil
        case .fiveMinutes: return 300
        case .fifteenMinutes: return 900
        case .thirtyMinutes: return 1800
        }
    }
}

public struct SyncPeer: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var address: String
    public var port: Int
    public var sharedKey: String
    public var isEnabled: Bool
    public var source: String
    public var lastSeenAt: Int64?

    public init(
        id: String = UUID().uuidString,
        name: String,
        address: String,
        port: Int = 9477,
        sharedKey: String,
        isEnabled: Bool = true,
        source: String = "tailscale",
        lastSeenAt: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.port = port
        self.sharedKey = sharedKey
        self.isEnabled = isEnabled
        self.source = source
        self.lastSeenAt = lastSeenAt
    }
}

public final class SlipSettings: ObservableObject {
    public static let shared = SlipSettings()

    public static let defaultIgnoredBundleIDs: [String] = [
        "com.apple.keychainaccess",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "in.sinew.Enpass-Desktop"
    ]

    private let defaults: UserDefaults

    @Published public var retentionPeriod: RetentionPeriod {
        didSet { defaults.set(retentionPeriod.rawValue, forKey: Keys.retentionPeriod) }
    }
    @Published public var alwaysPasteAsPlainText: Bool {
        didSet { defaults.set(alwaysPasteAsPlainText, forKey: Keys.alwaysPasteAsPlainText) }
    }
    @Published public var soundEffectsEnabled: Bool {
        didSet { defaults.set(soundEffectsEnabled, forKey: Keys.soundEffectsEnabled) }
    }
    @Published public var fetchLinkMetadata: Bool {
        didSet { defaults.set(fetchLinkMetadata, forKey: Keys.fetchLinkMetadata) }
    }
    @Published public var hideFromScreenCapture: Bool {
        didSet {
            defaults.set(hideFromScreenCapture, forKey: Keys.hideFromScreenCapture)
            NotificationCenter.default.post(name: .slipScreenCaptureSettingChanged, object: nil)
        }
    }
    @Published public var hideStickyNotesFromScreenCapture: Bool {
        didSet {
            defaults.set(hideStickyNotesFromScreenCapture, forKey: Keys.hideStickyNotesFromScreenCapture)
            NotificationCenter.default.post(name: .slipScreenCaptureSettingChanged, object: nil)
        }
    }
    @Published public var ignoredBundleIDs: [String] {
        didSet { defaults.set(ignoredBundleIDs, forKey: Keys.ignoredBundleIDs) }
    }
    @Published public var pasteStackSeparator: String {
        didSet { defaults.set(pasteStackSeparator, forKey: Keys.pasteStackSeparator) }
    }
    @Published public var lanAutoCopyReceived: Bool {
        didSet { defaults.set(lanAutoCopyReceived, forKey: Keys.lanAutoCopyReceived) }
    }
    @Published public var lanMaxUploadMB: Int {
        didSet { defaults.set(lanMaxUploadMB, forKey: Keys.lanMaxUploadMB) }
    }
    @Published public var lanAllowUploadByDefault: Bool {
        didSet { defaults.set(lanAllowUploadByDefault, forKey: Keys.lanAllowUploadByDefault) }
    }
    @Published public var lanAutoClosePolicy: LANAutoClosePolicy {
        didSet { defaults.set(lanAutoClosePolicy.rawValue, forKey: Keys.lanAutoClosePolicy) }
    }
    @Published public var maxCacheSizeMB: Int {
        didSet { defaults.set(maxCacheSizeMB, forKey: Keys.maxCacheSizeMB) }
    }
    @Published public var tailscaleEnabled: Bool {
        didSet { defaults.set(tailscaleEnabled, forKey: Keys.tailscaleEnabled) }
    }
    @Published public var tailscalePort: Int {
        didSet { defaults.set(tailscalePort, forKey: Keys.tailscalePort) }
    }
    @Published public var tailscalePeerAddress: String {
        didSet { defaults.set(tailscalePeerAddress, forKey: Keys.tailscalePeerAddress) }
    }
    @Published public var tailscaleLocalKey: String {
        didSet { defaults.set(tailscaleLocalKey, forKey: Keys.tailscaleLocalKey) }
    }
    @Published public var tailscalePeerKey: String {
        didSet { defaults.set(tailscalePeerKey, forKey: Keys.tailscalePeerKey) }
    }
    @Published public var tailscaleAutoPush: Bool {
        didSet { defaults.set(tailscaleAutoPush, forKey: Keys.tailscaleAutoPush) }
    }
    @Published public var tailscaleAutoWritePasteboard: Bool {
        didSet { defaults.set(tailscaleAutoWritePasteboard, forKey: Keys.tailscaleAutoWritePasteboard) }
    }
    @Published public var syncPeers: [SyncPeer] {
        didSet {
            if let data = try? JSONEncoder().encode(syncPeers) {
                defaults.set(data, forKey: Keys.syncPeers)
            }
        }
    }
    @Published public var autoCheckUpdates: Bool {
        didSet { defaults.set(autoCheckUpdates, forKey: Keys.autoCheckUpdates) }
    }
    @Published public var skippedUpdateVersion: String {
        didSet { defaults.set(skippedUpdateVersion, forKey: Keys.skippedUpdateVersion) }
    }
    @Published public var lastUpdateCheckTimestamp: TimeInterval {
        didSet { defaults.set(lastUpdateCheckTimestamp, forKey: Keys.lastUpdateCheckTimestamp) }
    }

    private enum Keys {
        static let retentionPeriod = "slip.retentionPeriod"
        static let alwaysPasteAsPlainText = "slip.alwaysPasteAsPlainText"
        static let soundEffectsEnabled = "slip.soundEffectsEnabled"
        static let fetchLinkMetadata = "slip.fetchLinkMetadata"
        static let hideFromScreenCapture = "slip.hideFromScreenCapture"
        static let hideStickyNotesFromScreenCapture = "slip.hideStickyNotesFromScreenCapture"
        static let ignoredBundleIDs = "slip.ignoredBundleIDs"
        static let pasteStackSeparator = "slip.pasteStackSeparator"
        static let lanAutoCopyReceived = "slip.lanAutoCopyReceived"
        static let lanMaxUploadMB = "slip.lanMaxUploadMB"
        static let lanAllowUploadByDefault = "slip.lanAllowUploadByDefault"
        static let lanAutoClosePolicy = "slip.lanAutoClosePolicy"
        static let maxCacheSizeMB = "slip.maxCacheSizeMB"
        static let tailscaleEnabled = "slip.tailscaleEnabled"
        static let tailscalePort = "slip.tailscalePort"
        static let tailscalePeerAddress = "slip.tailscalePeerAddress"
        static let tailscaleLocalKey = "slip.tailscaleLocalKey"
        static let tailscalePeerKey = "slip.tailscalePeerKey"
        static let tailscaleAutoPush = "slip.tailscaleAutoPush"
        static let tailscaleAutoWritePasteboard = "slip.tailscaleAutoWritePasteboard"
        static let syncPeers = "slip.syncPeers"
        static let autoCheckUpdates = "slip.autoCheckUpdates"
        static let skippedUpdateVersion = "slip.skippedUpdateVersion"
        static let lastUpdateCheckTimestamp = "slip.lastUpdateCheckTimestamp"
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let rawRetention = defaults.string(forKey: Keys.retentionPeriod) ?? RetentionPeriod.oneMonth.rawValue
        self.retentionPeriod = RetentionPeriod(rawValue: rawRetention) ?? .oneMonth
        self.alwaysPasteAsPlainText = defaults.bool(forKey: Keys.alwaysPasteAsPlainText)
        self.soundEffectsEnabled = defaults.object(forKey: Keys.soundEffectsEnabled) as? Bool ?? true
        self.fetchLinkMetadata = defaults.object(forKey: Keys.fetchLinkMetadata) as? Bool ?? true
        self.hideFromScreenCapture = defaults.bool(forKey: Keys.hideFromScreenCapture)
        self.hideStickyNotesFromScreenCapture = defaults.bool(forKey: Keys.hideStickyNotesFromScreenCapture)
        self.ignoredBundleIDs = defaults.stringArray(forKey: Keys.ignoredBundleIDs) ?? Self.defaultIgnoredBundleIDs
        self.pasteStackSeparator = defaults.string(forKey: Keys.pasteStackSeparator) ?? "\n"
        self.lanAutoCopyReceived = defaults.object(forKey: Keys.lanAutoCopyReceived) as? Bool ?? true
        self.lanMaxUploadMB = defaults.object(forKey: Keys.lanMaxUploadMB) as? Int ?? 500
        self.lanAllowUploadByDefault = defaults.bool(forKey: Keys.lanAllowUploadByDefault)
        let rawAutoClose = defaults.string(forKey: Keys.lanAutoClosePolicy) ?? LANAutoClosePolicy.onWindowClose.rawValue
        self.lanAutoClosePolicy = LANAutoClosePolicy(rawValue: rawAutoClose) ?? .onWindowClose
        self.maxCacheSizeMB = defaults.object(forKey: Keys.maxCacheSizeMB) as? Int ?? 512
        self.tailscaleEnabled = defaults.bool(forKey: Keys.tailscaleEnabled)
        let storedPort = defaults.object(forKey: Keys.tailscalePort) as? Int ?? 9477
        self.tailscalePort = min(max(storedPort, 1024), 65535)
        self.tailscalePeerAddress = defaults.string(forKey: Keys.tailscalePeerAddress) ?? ""
        if let existingKey = defaults.string(forKey: Keys.tailscaleLocalKey), !existingKey.isEmpty {
            self.tailscaleLocalKey = existingKey
        } else {
            let generated = Self.generateHexKey(byteCount: 32)
            defaults.set(generated, forKey: Keys.tailscaleLocalKey)
            self.tailscaleLocalKey = generated
        }
        self.tailscalePeerKey = defaults.string(forKey: Keys.tailscalePeerKey) ?? ""
        self.tailscaleAutoPush = defaults.object(forKey: Keys.tailscaleAutoPush) as? Bool ?? true
        self.tailscaleAutoWritePasteboard = defaults.object(forKey: Keys.tailscaleAutoWritePasteboard) as? Bool ?? true
        if let rawPeers = defaults.data(forKey: Keys.syncPeers),
           let decoded = try? JSONDecoder().decode([SyncPeer].self, from: rawPeers) {
            self.syncPeers = decoded
        } else {
            let legacyAddr = (defaults.string(forKey: Keys.tailscalePeerAddress) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacyAddr.isEmpty {
                let legacyKey = (defaults.string(forKey: Keys.tailscalePeerKey) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let key = legacyKey.isEmpty ? (defaults.string(forKey: Keys.tailscaleLocalKey) ?? "") : legacyKey
                let migrated = SyncPeer(
                    name: legacyAddr,
                    address: legacyAddr,
                    port: min(max(storedPort, 1024), 65535),
                    sharedKey: key,
                    isEnabled: true,
                    source: "manual"
                )
                self.syncPeers = [migrated]
            } else {
                self.syncPeers = []
            }
        }
        self.autoCheckUpdates = defaults.object(forKey: Keys.autoCheckUpdates) as? Bool ?? true
        self.skippedUpdateVersion = defaults.string(forKey: Keys.skippedUpdateVersion) ?? ""
        self.lastUpdateCheckTimestamp = defaults.double(forKey: Keys.lastUpdateCheckTimestamp)
    }

    public static func generateHexKey(byteCount: Int = 32) -> String {
        let count = max(16, byteCount)
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in 0..<count {
                bytes[i] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public var lanMaxUploadBytes: Int64 {
        let clampedMB = min(max(1, lanMaxUploadMB), 4096)
        return Int64(clampedMB) * 1024 * 1024
    }

    public func threadSafeRetentionPeriod() -> RetentionPeriod {
        let raw = defaults.string(forKey: Keys.retentionPeriod) ?? RetentionPeriod.oneMonth.rawValue
        return RetentionPeriod(rawValue: raw) ?? .oneMonth
    }
}

public extension Notification.Name {
    static let slipScreenCaptureSettingChanged = Notification.Name("com.slip.screenCaptureSettingChanged")
    static let slipDatabaseDidChange = Notification.Name("com.slip.databaseDidChange")
}
