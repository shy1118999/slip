import Foundation
import AppKit
import Combine

public final class ClipboardMonitor: ObservableObject {
    @Published public private(set) var isPaused: Bool = false

    private let pasteboard: NSPasteboard
    private let database: DatabaseManager
    private let blobStorage: BlobStorage
    private let linkFetcher: LinkMetadataFetcher
    private let settings: SlipSettings

    private let pollQueue = DispatchQueue(label: "com.slip.clipboard.monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var lastChangeCount: Int
    private var pausedOnPollQueue: Bool = false

    public var onClipCaptured: ((ClipItem) -> Void)?

    public init(
        pasteboard: NSPasteboard = .general,
        database: DatabaseManager,
        blobStorage: BlobStorage,
        linkFetcher: LinkMetadataFetcher = LinkMetadataFetcher(),
        settings: SlipSettings = .shared
    ) {
        self.pasteboard = pasteboard
        self.database = database
        self.blobStorage = blobStorage
        self.linkFetcher = linkFetcher
        self.settings = settings
        self.lastChangeCount = pasteboard.changeCount
    }

    public func start() {
        stop()
        lastChangeCount = pasteboard.changeCount
        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(250), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            self?.checkPasteboard()
        }
        timer.resume()
        self.timer = timer
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    public func setPaused(_ paused: Bool) {
        pollQueue.async {
            self.pausedOnPollQueue = paused
            if !paused {
                self.lastChangeCount = self.pasteboard.changeCount
            }
        }
        DispatchQueue.main.async {
            self.isPaused = paused
        }
    }

    public func togglePaused() {
        setPaused(!isPaused)
    }

    private func checkPasteboard() {
        let currentCount = pasteboard.changeCount
        guard currentCount != lastChangeCount else { return }
        lastChangeCount = currentCount

        if pausedOnPollQueue { return }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleId = frontApp?.bundleIdentifier
        let appName = frontApp?.localizedName

        if let bundleId, settings.ignoredBundleIDs.contains(bundleId) {
            return
        }

        let snapshot = PasteboardSnapshot.capture(from: pasteboard)
        guard let parsed = PasteboardParser.parse(
            snapshot: snapshot,
            blobStorage: blobStorage,
            sourceBundleId: bundleId,
            sourceAppName: appName
        ) else {
            return
        }

        do {
            for blob in parsed.blobs {
                try database.insertBlobIfNeeded(blob)
            }
            let result = try database.upsertClipItem(parsed.item)
            let savedItem = result.item

            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .slipDatabaseDidChange, object: nil)
                self.onClipCaptured?(savedItem)
            }

            if savedItem.type == .link,
               settings.fetchLinkMetadata,
               savedItem.linkTitle == nil,
               let urlString = savedItem.plainText {
                Task.detached(priority: .utility) { [weak self] in
                    guard let self else { return }
                    if let meta = await self.linkFetcher.fetchMetadata(for: urlString, blobStorage: self.blobStorage) {
                        if let fav = meta.faviconBlob {
                            try? self.database.insertBlobIfNeeded(fav)
                        }
                        if let thumb = meta.thumbBlob {
                            try? self.database.insertBlobIfNeeded(thumb)
                        }
                        try? self.database.updateLinkMetadata(
                            itemId: savedItem.id,
                            title: meta.title,
                            description: meta.description,
                            faviconBlobId: meta.faviconBlob?.id,
                            thumbBlobId: meta.thumbBlob?.id
                        )
                        await MainActor.run {
                            NotificationCenter.default.post(name: .slipDatabaseDidChange, object: nil)
                        }
                    }
                }
            }
        } catch {
            // Silently ignore transient storage errors during background polling
        }
    }

    deinit {
        stop()
    }
}
