import Foundation

public final class CleanupScheduler {
    private let database: DatabaseManager
    private let blobStorage: BlobStorage
    private let settings: SlipSettings
    private let queue = DispatchQueue(label: "com.slip.cleanup", qos: .utility)
    private var timer: DispatchSourceTimer?
    public var protectedItemIdsProvider: (() -> Set<String>)?

    public init(
        database: DatabaseManager,
        blobStorage: BlobStorage,
        settings: SlipSettings = .shared
    ) {
        self.database = database
        self.blobStorage = blobStorage
        self.settings = settings
    }

    public func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            // First run 10 seconds after launch, then every 6 hours
            timer.schedule(deadline: .now() + 10, repeating: .seconds(6 * 3600), leeway: .seconds(60))
            timer.setEventHandler { [weak self] in
                _ = self?.executeCleanupOnQueue(minBlobAgeMs: 60_000)
            }
            timer.resume()
            self.timer = timer
        }
    }

    public func stop() {
        let currentTimer = queue.sync { () -> DispatchSourceTimer? in
            let t = self.timer
            self.timer = nil
            return t
        }
        currentTimer?.cancel()
    }

    @discardableResult
    public func runCleanupNow(minBlobAgeMs: Int64 = 0) -> (expiredClips: Int, collectedBlobs: Int) {
        queue.sync {
            executeCleanupOnQueue(minBlobAgeMs: minBlobAgeMs)
        }
    }

    public func runCleanupInBackground(
        minBlobAgeMs: Int64 = 0,
        completion: (((expiredClips: Int, collectedBlobs: Int)) -> Void)? = nil
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.executeCleanupOnQueue(minBlobAgeMs: minBlobAgeMs)
            if let completion {
                DispatchQueue.main.async {
                    completion(result)
                }
            }
        }
    }

    private func executeCleanupOnQueue(minBlobAgeMs: Int64) -> (expiredClips: Int, collectedBlobs: Int) {
        let retention = settings.threadSafeRetentionPeriod()
        // protectedItemIdsProvider must be thread-safe (lock-backed) so we never call DispatchQueue.main.sync from queue
        let protectedIds = protectedItemIdsProvider?() ?? []

        var expiredCount = 0
        if let duration = retention.durationSeconds {
            let cutoffMs = Date.nowMillis - Int64(duration * 1000)
            expiredCount = (try? database.deleteExpiredHistory(
                olderThanTimestampMs: cutoffMs,
                protectedItemIds: protectedIds
            )) ?? 0
        }
        let blobCount = (try? database.collectGarbageBlobs(
            blobStorage: blobStorage,
            minAgeMs: minBlobAgeMs
        )) ?? 0

        if expiredCount > 0 {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .slipDatabaseDidChange, object: nil)
            }
        }
        return (expiredCount, blobCount)
    }

    deinit {
        timer?.cancel()
    }
}
