import Foundation

/// A made-up second device for UI tests on a simulator (`--ui-sync-peer`): a Mac that plays
/// Focus and logged a short night that ended an hour ago. The app writes it into the throwaway
/// fixture vault, so `SjelSync` runs its real merge and the views show the result.
public enum SyncPeerFixture {
    public static let device = "Mac"
    public static let deviceID = "ui-test-peer-mac"
    /// Hours in the peer's last night; below `MomentComposer.sleepNeedHours` minus the
    /// short-night margin, so the phone shows the short-night card.
    public static let lastNightHours = 5.0

    /// - Parameters:
    ///   - nights: the hours of the last nights, the newest first.
    ///   - isPlaying: whether the Mac plays Focus now.
    public static func file(now: Date = Date(), nights: [Double] = [lastNightHours], isPlaying: Bool = true) -> SyncFile {
        let records = nights.enumerated().map { index, hours in
            let stop = now.addingTimeInterval(-3600 - Double(index) * 86_400)
            let bed = stop.addingTimeInterval(-hours * 3600)
            return NightRecord(bedtime: bed, onset: nil, windowStart: stop, windowEnd: stop, cycleMinutes: 90,
                               plannedWake: stop, wake: stop, reason: nil, stoppedAt: stop, sound: .warmRain,
                               movement: MovementLog(start: bed), event: nil, kind: .overnight)
        }
        var entries: [String: SyncEntry] = [:]
        if let json = SoundscapeSyncDomains.encode(records) {
            entries["sleep.history"] = SyncEntry(updatedAt: now, json: json)
        }
        return SyncFile(deviceID: deviceID, device: device, writtenAt: now, entries: entries,
                        live: isPlaying ? SyncLiveStatus(mode: .focus, isPlaying: true, sessionEndDate: now.addingTimeInterval(25 * 60)) : nil)
    }
}
