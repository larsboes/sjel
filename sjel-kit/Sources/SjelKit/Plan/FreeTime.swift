import Foundation

/// Finds the free time between events. It reads no calendar and changes nothing.
public struct FreeTime: Sendable, Equatable {
    /// The hours of a day in which a task can lie, in minutes after midnight.
    public var from = 8 * 60
    public var until = 21 * 60
    /// The pause before and after an event.
    public var pause = 10
    public init() {}

    /// The free ranges of the days from `now`, at least `minutes` long. All-day events do not block.
    public func gaps(_ events: [TodayFeed.Event], minutes: Int, now: Date, days: Int, calendar: Calendar = .current) -> [DateInterval] {
        let busy = events.filter { !$0.allDay && $0.end > $0.start }.sorted { $0.start < $1.start }
        return (0..<days).flatMap { offset -> [DateInterval] in
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)),
                  let opens = calendar.date(bySettingHour: from / 60, minute: from % 60, second: 0, of: day),
                  let closes = calendar.date(bySettingHour: until / 60, minute: until % 60, second: 0, of: day) else { return [] }
            var start = max(opens, Self.nextQuarter(now, calendar))
            var found: [DateInterval] = []
            func close(at end: Date) {
                if end.timeIntervalSince(start) >= Double(minutes) * 60 { found.append(DateInterval(start: start, end: end)) }
            }
            for event in busy where event.end > opens && event.start < closes {
                close(at: event.start - Double(pause) * 60)
                start = max(start, Self.nextQuarter(event.end + Double(pause) * 60, calendar))
            }
            close(at: closes)
            return found
        }
    }

    /// The start of each gap as one offer for each part of the day, so that the list stays short.
    public func offers(_ events: [TodayFeed.Event], minutes: Int, now: Date, days: Int = 7, limit: Int = 6, calendar: Calendar = .current) -> [DateInterval] {
        Array(gaps(events, minutes: minutes, now: now, days: days, calendar: calendar).map { DateInterval(start: $0.start, duration: Double(minutes) * 60) }.prefix(limit))
    }

    /// The first event that lies in the slot. The app asks again right before it saves.
    public static func conflict(_ slot: DateInterval, in events: [TodayFeed.Event]) -> TodayFeed.Event? {
        events.first { !$0.allDay && $0.start < slot.end && $0.end > slot.start }
    }

    static func nextQuarter(_ date: Date, _ calendar: Calendar) -> Date {
        let quarter: TimeInterval = 15 * 60
        return Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / quarter).rounded(.up) * quarter)
    }
}
