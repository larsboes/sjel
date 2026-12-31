import Foundation

/// The hours of the last nights for the chart. Apple Health wins for a night that both know, as in `RestSummary`.
/// Naps do not count.
public struct SleepTrend: Equatable, Sendable {
    public struct Night: Equatable, Sendable, Identifiable {
        /// The start of the day on which the night ended.
        public let day: Date
        public let hours: Double
        public var id: Date { day }
    }

    public static let days = 30

    /// The oldest first. A night that nobody recorded is missing, so it is not a night without sleep.
    public let nights: [Night]
    /// The first and the last day that the chart shows.
    public let range: ClosedRange<Date>

    public var average: Double {
        nights.isEmpty ? 0 : nights.map(\.hours).reduce(0, +) / Double(nights.count)
    }

    public init(history: [NightRecord], health: [Night], now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let range = (calendar.date(byAdding: .day, value: 1 - Self.days, to: today) ?? today)...today
        var hours: [Date: Double] = [:]
        for record in history where record.sessionKind == .overnight {
            let day = calendar.startOfDay(for: record.stoppedAt)
            hours[day] = max(hours[day] ?? 0, record.sleptHours)
        }
        for night in health { hours[night.day] = night.hours }
        self.range = range
        nights = hours.filter { range.contains($0.key) }.sorted { $0.key < $1.key }.map { Night(day: $0.key, hours: $0.value) }
    }

    /// The recorded night whose bar is closest to a moment on the axis. A bar reaches over its whole day.
    public func night(at moment: Date) -> Night? {
        func distance(_ night: Night) -> TimeInterval { abs(night.day.addingTimeInterval(12 * 3600).timeIntervalSince(moment)) }
        return nights.min { distance($0) < distance($1) }
    }

    static func nights(_ sessions: [SleepSession], calendar: Calendar = .current) -> [Night] {
        sessions.map { Night(day: calendar.startOfDay(for: $0.end), hours: $0.asleepSeconds / 3600) }
    }
}
