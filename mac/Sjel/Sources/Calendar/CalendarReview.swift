import Foundation

struct ReviewCalendar: Identifiable, Sendable {
    let id: String
    let title: String
    let accountID: String
    let account: String
    let writable: Bool

    var label: String { "\(title) · \(account)" }
}

struct ReviewEvent: Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let calendarID: String
        let itemID: String
        let occurrence: Date
    }

    let id: ID
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
    let isPersonalOneOff: Bool
    var vaultSyncID: UUID? = nil

    var calendarID: String { id.calendarID }
    var displayTitle: String { title.isEmpty ? "Untitled event" : title }
}

struct CalendarReview: Sendable {
    struct Group: Identifiable, Sendable {
        let calendar: ReviewCalendar
        let events: [ReviewEvent]
        var id: String { calendar.id }
    }

    struct Duplicate: Identifiable, Sendable {
        let events: [ReviewEvent]
        var id: ReviewEvent.ID { events[0].id }
    }

    private struct EventKey: Hashable {
        let title: String
        let start: Date
        let end: Date
        let allDay: Bool

        init?(_ event: ReviewEvent) {
            let title = CalendarReview.normalize(event.title)
            guard event.isPersonalOneOff, !title.isEmpty else { return nil }
            self.title = title
            start = event.start
            end = event.end
            allDay = event.allDay
        }
    }

    static let reviewDays = 90
    let range: Range<Date>
    let groups: [Group]
    let duplicates: [Duplicate]
    let eventCount: Int
    private let duplicateIDs: Set<ReviewEvent.ID>

    static func window(from now: Date, calendar: Calendar = .current) -> Range<Date> {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: reviewDays, to: start)
            ?? start.addingTimeInterval(Double(reviewDays) * 86_400)
        return start..<end
    }

    init(range: Range<Date>, calendars: [ReviewCalendar], events: [ReviewEvent]) {
        self.range = range
        let calendarIDs = Set(calendars.map(\.id))
        var seen = Set<ReviewEvent.ID>()
        let events = events.filter { event in
            event.end >= event.start && event.start < range.upperBound
                && (event.end > range.lowerBound || range.contains(event.start))
                && calendarIDs.contains(event.calendarID) && seen.insert(event.id).inserted
        }.sorted(by: Self.eventOrder)
        eventCount = events.count

        let byCalendar = Dictionary(grouping: events, by: \.calendarID)
        groups = calendars.sorted {
            let order = $0.label.localizedStandardCompare($1.label)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }.map { Group(calendar: $0, events: byCalendar[$0.id, default: []]) }

        var byKey: [EventKey: [ReviewEvent]] = [:]
        for event in events {
            if let key = EventKey(event) { byKey[key, default: []].append(event) }
        }
        let duplicates = byKey.values.filter { $0.count > 1 }.map(Duplicate.init)
            .sorted { Self.eventOrder($0.events[0], $1.events[0]) }
        self.duplicates = duplicates
        duplicateIDs = Set(duplicates.flatMap { $0.events.map(\.id) })
    }

    func destinations(from sourceID: String?) -> [ReviewCalendar] {
        guard let source = groups.first(where: { $0.id == sourceID })?.calendar,
              source.writable else { return [] }
        return groups.map(\.calendar).filter {
            $0.id != source.id && $0.writable && $0.accountID == source.accountID
        }
    }

    func proposedMoves(from sourceID: String?, to targetID: String?, titleContains: String) -> [ReviewEvent] {
        let needle = Self.normalize(titleContains)
        guard !needle.isEmpty, destinations(from: sourceID).contains(where: { $0.id == targetID }),
              let source = groups.first(where: { $0.id == sourceID }) else { return [] }
        return source.events.filter {
            $0.isPersonalOneOff && !duplicateIDs.contains($0.id) && Self.normalize($0.title).contains(needle)
        }
    }

    static func normalize(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private static func eventOrder(_ lhs: ReviewEvent, _ rhs: ReviewEvent) -> Bool {
        if lhs.start != rhs.start { return lhs.start < rhs.start }
        if lhs.end != rhs.end { return lhs.end < rhs.end }
        if lhs.title != rhs.title { return lhs.title < rhs.title }
        if lhs.calendarID != rhs.calendarID { return lhs.calendarID < rhs.calendarID }
        if lhs.id.itemID != rhs.id.itemID { return lhs.id.itemID < rhs.id.itemID }
        return lhs.id.occurrence < rhs.id.occurrence
    }
}
