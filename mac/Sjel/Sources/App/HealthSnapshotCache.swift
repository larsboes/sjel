import Foundation
import os
import SoundscapeKit

/// Short-TTL cache for `.smiverk-health.json` keyed by file mtime and size so launch reads across
/// `MenuBarExtra`, `SjelWindow`, and `TodayDashboardView` decode the snapshot once.
enum HealthSnapshotCache {
    private struct Stamp: Equatable {
        let mtime: TimeInterval?
        let size: Int?
    }

    private struct Entry {
        let url: URL
        let stamp: Stamp
        let loadedAt: ContinuousClock.Instant
        let value: HealthSleepSummary?
    }

    private static let cache = OSAllocatedUnfairLock<Entry?>(initialState: nil)

    static func load(from url: URL = SjelPaths.healthSnapshot, maxAge: TimeInterval = 5) -> HealthSleepSummary? {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let stamp = Stamp(mtime: values?.contentModificationDate?.timeIntervalSinceReferenceDate, size: values?.fileSize)
        let now = ContinuousClock.now
        if let hit = cache.withLock({ entry -> HealthSleepSummary?? in
            guard let entry, entry.url == url, entry.stamp == stamp,
                  now - entry.loadedAt < .seconds(maxAge) else { return nil }
            return entry.value
        }) {
            return hit
        }
        let summary: HealthSleepSummary?
        if let data = try? Data(contentsOf: url) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            summary = try? decoder.decode(HealthSleepSummary.self, from: data)
        } else {
            summary = nil
        }
        cache.withLock { $0 = Entry(url: url, stamp: stamp, loadedAt: now, value: summary) }
        return summary
    }
}
