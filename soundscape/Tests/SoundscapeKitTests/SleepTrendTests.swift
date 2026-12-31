@testable import SoundscapeKit
import XCTest

final class SleepTrendTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    /// 4 March 2030, 10:00.
    private var now: Date { calendar.date(from: DateComponents(year: 2030, month: 3, day: 4, hour: 10))! }

    private func night(daysAgo: Int, hours: Double, kind: SleepSessionKind = .overnight) -> NightRecord {
        let stop = calendar.date(byAdding: .day, value: -daysAgo, to: now)!.addingTimeInterval(-3 * 3600)
        let bed = stop.addingTimeInterval(-hours * 3600)
        return NightRecord(bedtime: bed, onset: nil, windowStart: stop, windowEnd: stop, cycleMinutes: 90, plannedWake: stop,
                           wake: stop, reason: nil, stoppedAt: stop, sound: .warmRain, movement: MovementLog(start: bed),
                           event: nil, kind: kind)
    }

    private func day(_ daysAgo: Int) -> Date { calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))! }

    func testHealthWinsForTheSameNightAndTheLogFillsTheRest() {
        // The Watch night starts before midnight and belongs to the morning.
        let start = day(1).addingTimeInterval(-3600)
        let asleep = start.addingTimeInterval(6 * 3600)
        let watch = SleepNights.nights([SleepSegment(source: "watch", stage: .core, start: start, end: asleep),
                                        SleepSegment(source: "watch", stage: .awake, start: asleep, end: asleep.addingTimeInterval(3600))],
                                       calendar: calendar)
        let trend = SleepTrend(history: [night(daysAgo: 0, hours: 8), night(daysAgo: 1, hours: 7.5), night(daysAgo: 1, hours: 1, kind: .powerNap)],
                               health: SleepTrend.nights(watch, calendar: calendar), now: now, calendar: calendar)
        XCTAssertEqual(trend.nights.map(\.day), [day(1), day(0)])
        XCTAssertEqual(trend.nights[0].hours, 6, accuracy: 0.01)
        XCTAssertEqual(trend.average, 7, accuracy: 0.01)
    }

    func testTheWholeBarPicksItsNight() {
        let trend = SleepTrend(history: [night(daysAgo: 0, hours: 7), night(daysAgo: 1, hours: 6), night(daysAgo: 5, hours: 8)],
                               health: [], now: now, calendar: calendar)
        XCTAssertEqual(trend.night(at: day(1).addingTimeInterval(23 * 3600))?.day, day(1))
        XCTAssertEqual(trend.night(at: day(0).addingTimeInterval(3600))?.day, day(0))
        XCTAssertEqual(trend.night(at: day(4))?.day, day(5), "A day without a night picks the closest one")
    }

    func testOnlyTheLastDaysCountAndAMissingNightIsNotZero() {
        let history = [night(daysAgo: 0, hours: 7), night(daysAgo: 29, hours: 9), night(daysAgo: 30, hours: 1)]
        let trend = SleepTrend(history: history, health: [], now: now, calendar: calendar)
        XCTAssertEqual(trend.nights.map(\.day), [day(29), day(0)])
        XCTAssertEqual(trend.average, 8, accuracy: 0.01)
        XCTAssertEqual(SleepTrend(history: [], health: [], now: now, calendar: calendar).average, 0)
    }
}
