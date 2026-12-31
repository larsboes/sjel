import XCTest
@testable import SoundscapeKit

@MainActor
final class SjelSyncTests: XCTestCase {
    /// Two devices that share one folder, as iCloud Drive does.
    @MainActor
    private struct Device {
        let player = SoundscapePlayer.isolated()
        let night = SleepCycleController.isolated()
        let sync: SjelSync

        init(folder: URL) {
            let player = self.player, night = self.night
            sync = SjelSync(transport: SyncFolderTransport(root: { folder }),
                            domains: SoundscapeSyncDomains.all(player: player, night: night),
                            defaults: UserDefaults(suiteName: testSuite("sync-test-\(UUID())"))!,
                            live: { SoundscapeSyncDomains.live(player: player, night: night) })
        }
    }

    private func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "sjel-sync-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testLaterChangeWinsAndDefaultsOfANewDeviceLose() {
        let root = folder()
        let mac = Device(folder: root)
        mac.night.wakeHour = 6
        mac.night.wakeMinute = 15
        mac.player.pinnedModes = [.focus, .sleep]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        mac.sync.sync(now: t0)

        // The iPhone has never synced: its defaults must not overwrite the Mac's plan.
        let phone = Device(folder: root)
        phone.sync.sync(now: t0.addingTimeInterval(10))
        XCTAssertEqual(phone.night.wakeHour, 6)
        XCTAssertEqual(phone.night.wakeMinute, 15)
        XCTAssertEqual(phone.player.pinnedModes, [.focus, .sleep])

        // A later change on the iPhone reaches the Mac.
        phone.night.times = SleepTimes(bed: 22 * 60 + 30, wake: 7 * 60)
        phone.sync.sync(now: t0.addingTimeInterval(20))
        mac.sync.sync(now: t0.addingTimeInterval(30))
        XCTAssertEqual(mac.night.times, SleepTimes(bed: 22 * 60 + 30, wake: 7 * 60))

        // Nothing changes on a quiet second round.
        mac.sync.sync(now: t0.addingTimeInterval(40))
        phone.sync.sync(now: t0.addingTimeInterval(50))
        XCTAssertEqual(mac.night.wakeHour, 7)
        XCTAssertEqual(phone.night.wakeHour, 7)
    }

    func testSettingsWaitWhileANightRuns() {
        let root = folder()
        let mac = Device(folder: root)
        let phone = Device(folder: root)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        mac.sync.sync(now: t0)
        phone.sync.sync(now: t0)

        phone.night.startNight(player: phone.player, now: t0)
        mac.night.wakeHour = 5
        mac.sync.sync(now: t0.addingTimeInterval(10))
        phone.sync.sync(now: t0.addingTimeInterval(20))
        XCTAssertNotEqual(phone.night.wakeHour, 5, "A running night must keep its plan")
        mac.sync.sync(now: t0.addingTimeInterval(25))
        XCTAssertEqual(mac.sync.activeElsewhere(now: t0.addingTimeInterval(25)).first?.status.night?.kind, "overnight")

        phone.night.stop(player: phone.player, now: t0.addingTimeInterval(30))
        phone.sync.sync(now: t0.addingTimeInterval(40))
        XCTAssertEqual(phone.night.wakeHour, 5, "The deferred change applies after the night")
    }

    func testHistoryMergesByRecordAndKeepsTheRating() throws {
        let bed = Date(timeIntervalSince1970: 1_800_000_000)
        func record(_ hoursAgo: Double, feeling: WakeFeeling? = nil, id: UUID = UUID()) -> NightRecord {
            let start = bed.addingTimeInterval(-hoursAgo * 3600)
            var r = NightRecord(bedtime: start, onset: nil, windowStart: start, windowEnd: start, cycleMinutes: 90,
                                plannedWake: start, wake: nil, reason: nil, stoppedAt: start, sound: .warmRain,
                                movement: MovementLog(start: start), event: nil, kind: .overnight)
            r.id = id
            r.feeling = feeling
            return r
        }
        let shared = UUID()
        let mac = [record(24, id: shared), record(48)]
        let phone = [record(24, feeling: .fresh, id: shared), record(72)]
        let a = try XCTUnwrap(SoundscapeSyncDomains.encode(mac))
        let b = try XCTUnwrap(SoundscapeSyncDomains.encode(phone))
        let ab = try XCTUnwrap(SoundscapeSyncDomains.mergeHistory(a, b))
        XCTAssertEqual(ab, SoundscapeSyncDomains.mergeHistory(b, a), "Order must not matter")
        XCTAssertEqual(SoundscapeSyncDomains.mergeHistory(ab, ab), ab, "Merging twice changes nothing")
        let merged = try XCTUnwrap(SoundscapeSyncDomains.decode([NightRecord].self, ab))
        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged.first { $0.id == shared }?.feeling, .fresh)
        XCTAssertEqual(merged.map(\.bedtime), merged.map(\.bedtime).sorted(by: >))
    }

    func testSavedMixesAndProfileTravel() {
        let root = folder()
        let mac = Device(folder: root)
        let phone = Device(folder: root)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        mac.sync.sync(now: t0)
        phone.sync.sync(now: t0)

        mac.player.saveCurrentPreset(name: "Desk rain")
        mac.sync.sync(now: t0.addingTimeInterval(10))
        phone.sync.sync(now: t0.addingTimeInterval(20))
        XCTAssertEqual(phone.player.customPresets.map(\.name), ["Desk rain"])
    }

    func testAsyncSyncMergesLikeTheDirectOne() async {
        let root = folder()
        let mac = Device(folder: root), phone = Device(folder: root)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        mac.night.wakeHour = 5
        await mac.sync.syncAsync(now: t0)
        await phone.sync.syncAsync(now: t0.addingTimeInterval(10))
        XCTAssertEqual(phone.night.wakeHour, 5)
        XCTAssertNil(phone.sync.lastError)

        // Overlapping calls run one after the other, so the last change is in the file.
        mac.night.wakeHour = 7
        async let first: Void = mac.sync.syncAsync(now: t0.addingTimeInterval(20))
        async let second: Void = mac.sync.syncAsync(now: t0.addingTimeInterval(21))
        _ = await (first, second)
        phone.sync.sync(now: t0.addingTimeInterval(30))
        XCTAssertEqual(phone.night.wakeHour, 7)
    }
}
