import Foundation

/// Something to go to, read from its record. `web/README.md#events` owns the fields.
public struct PlanEvent: Identifiable, Equatable, Sendable {
    public enum Verdict: String, Sendable, CaseIterable, Identifiable {
        case go, maybe, not
        public var id: Self { self }
        public var title: String { rawValue.capitalized }
        public var symbol: String {
            switch self {
            case .go: "checkmark"
            case .maybe: "questionmark"
            case .not: "xmark"
            }
        }
    }
    public let record: SharedRecord
    /// Nil until the owner judges it.
    public let verdict: Verdict?
    public let day, start, lastDay: Date?
    public let end: Date?
    public let kind, venue, city, price: String
    /// Why the owner judged it so, in their own words. Often empty.
    public let reason: String
    public let link: URL?
    public let position: (lat: Double, lon: Double)?
    public var id: String { record.id }
    public var title: String { record.name }

    public init(_ record: SharedRecord, calendar: Calendar = .current) {
        func text(_ name: String) -> String { record.fields[name]?.text ?? "" }
        self.record = record
        verdict = Verdict(rawValue: text("verdict"))
        day = PlanDate.day(text("day"), calendar)
        lastDay = PlanDate.day(text("end_day"), calendar) ?? day
        start = PlanDate.moment("\(text("day"))T\(text("time"))", calendar)
        let ends = PlanDate.moment("\(text("end_day").isEmpty ? text("day") : text("end_day"))T\(text("end_time"))", calendar)
        if let ends, let start, ends <= start, text("end_day").isEmpty {
            // A concert that ends at 01:00 ends on the next day.
            end = calendar.date(byAdding: .day, value: 1, to: ends)
        } else { end = ends }
        (kind, venue, city, price, reason) = (text("kind"), text("venue"), text("city"), text("price"), text("reason"))
        link = URL(string: text("url")).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil }
        position = record.point.map { ($0.latitude, $0.longitude) }
    }

    /// The time that the event takes. Without an end it is 2 hours. Nil without a start.
    var slot: DateInterval? { start.map { DateInterval(start: $0, end: max(end ?? $0.addingTimeInterval(2 * 3600), $0)) } }

    public func isOver(_ now: Date, _ calendar: Calendar = .current) -> Bool { (end ?? lastDay ?? day).map { max($0, calendar.startOfDay(for: lastDay ?? day ?? $0) + 86_399) < now } ?? false }

    /// `Sat 9 Jan · 20:00 · Tide Hall`
    public func detail(_ now: Date, _ calendar: Calendar = .current) -> String {
        let when = day.map { day in lastDay.map { $0 > day } ?? false ? "\(PlanDate.label(day, now: now, calendar)) – \(PlanDate.label(lastDay!, now: now, calendar))" : PlanDate.label(day, now: now, calendar) }
        return [when, start.map { PlanDate.text(time: $0, calendar) }, [venue, city].filter { !$0.isEmpty }.joined(separator: ", "), price].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    public static func == (a: Self, b: Self) -> Bool { a.record == b.record }
}

extension SharedRecord {
    /// The position of a place, a person or an event.
    public var point: RoutePoint? {
        let point = fields["coordinates"]?.words.compactMap(Double.init) ?? []
        return point.count == 2 && abs(point[0]) <= 90 && abs(point[1]) <= 180 ? RoutePoint(name: name, latitude: point[0], longitude: point[1]) : nil
    }
}
