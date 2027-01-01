import Foundation

/// Finds the free time between events. It reads no calendar and changes nothing.
public struct FreeTime: Sendable, Equatable {
    /// The hours of a day in which a task can lie, in minutes after midnight, when the owner's hours are not known. The web app has the same: `USUAL` in `hours.ts`.
    public static let usual = 8 * 60..<21 * 60
    private let hours: PlanHours?
    private let part: PlanHours.Part
    /// The pause before and after an event.
    public var pause = 10

    /// - Parameter part: a task of the job lies in the work hours.
    public init(_ hours: PlanHours? = nil, part: PlanHours.Part = .free) { (self.hours, self.part) = (hours, part) }

    /// The free ranges of the days from `now`, at least `minutes` long. All-day events do not block.
    public func gaps(_ events: [TodayFeed.Event], minutes: Int, now: Date, days: Int, calendar: Calendar = .current) -> [DateInterval] {
        let busy = events.filter { !$0.allDay && $0.end > $0.start }.sorted { $0.start < $1.start }
        return (0..<days).flatMap { offset -> [DateInterval] in
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { return [] }
            let open = hours?.ranges(part, on: PlanDate.text(day: day, calendar)) ?? (part == .free ? [Self.usual] : [])
            return open.flatMap { range -> [DateInterval] in
                guard let opens = Self.date(range.lowerBound, of: day, calendar), let closes = Self.date(range.upperBound, of: day, calendar) else { return [] }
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
    }

    /// The end of a day is the midnight after it, which is no hour of that day.
    private static func date(_ minute: Int, of day: Date, _ calendar: Calendar) -> Date? {
        minute < 24 * 60 ? calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day) : calendar.date(byAdding: .day, value: 1, to: day)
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
