import XCTest
@testable import SoundscapeKit

final class RestSummaryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func night(daysAgo: Double, hours: Double, feeling: WakeFeeling? = nil, kind: SleepSessionKind = .overnight) -> NightRecord {
        let stop = now.addingTimeInterval(-daysAgo * 86_400)
        let bed = stop.addingTimeInterval(-hours * 3600)
        var r = NightRecord(bedtime: bed, onset: nil, windowStart: stop, windowEnd: stop, cycleMinutes: 90, plannedWake: stop,
                            wake: stop, reason: nil, stoppedAt: stop, sound: .warmRain, movement: MovementLog(start: bed),
                            event: nil, kind: kind)
        r.feeling = feeling
        return r
    }

    func testLogFillsWhatHealthDoesNotKnow() throws {
        let history = [night(daysAgo: 0.3, hours: 5, feeling: .groggy), night(daysAgo: 0.4, hours: 0.4, kind: .powerNap),
                       night(daysAgo: 2, hours: 7, feeling: .fresh), night(daysAgo: 9, hours: 8)]
        let summary = try XCTUnwrap(RestSummary.make(history: history, health: nil, now: now))
        XCTAssertEqual(summary.lastNightHours ?? 0, 5, accuracy: 0.01)
        XCTAssertEqual(summary.weekAverageHours ?? 0, 6, accuracy: 0.01, "Naps do not count")
        XCTAssertEqual(summary.previousWeekAverageHours ?? 0, 8, accuracy: 0.01)
        XCTAssertEqual(summary.freshWakes, 1)
        XCTAssertEqual(summary.groggyWakes, 1)
    }

    func testRecentHealthWinsAndOldHealthIsIgnored() throws {
        let history = [night(daysAgo: 0.3, hours: 5)]
        let health = HealthSleepSummary(lastSleepHours: 6.5, recentSleepHours: [6.8], updatedAt: now.addingTimeInterval(-3600))
        XCTAssertEqual(RestSummary.make(history: history, health: health, now: now)?.lastNightHours, 6.5)
        let stale = HealthSleepSummary(lastSleepHours: 6.5, updatedAt: now.addingTimeInterval(-3 * 86_400))
        XCTAssertEqual(RestSummary.make(history: history, health: stale, now: now)?.lastNightHours ?? 0, 5, accuracy: 0.01)
        XCTAssertNil(RestSummary.make(history: [], health: nil, now: now))
    }
}
