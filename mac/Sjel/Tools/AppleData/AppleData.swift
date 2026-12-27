import CryptoKit
import Foundation

/// The rules of `apple-data` without EventKit and Contacts, so that a test needs no access to real data.
struct AppleDataError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// A day or a time with an offset, as the command takes and prints it. The end of an all-day event is exclusive.
struct EventTime: Equatable {
    let date: Date
    let allDay: Bool

    init(date: Date, allDay: Bool) { (self.date, self.allDay) = (date, allDay) }

    init(_ raw: String, zone: TimeZone = .current) throws {
        let day = Date.ISO8601FormatStyle(timeZone: zone).year().month().day()
        if raw.count == 10, let date = try? Date(raw, strategy: day), date.formatted(day) == raw {
            self.init(date: date, allDay: true)
        } else if raw.contains("T"), let date = try? Date(raw, strategy: .iso8601) {
            self.init(date: date, allDay: false)
        } else {
            throw AppleDataError("Use a date YYYY-MM-DD or a time with an offset, such as 2030-01-01T10:00:00+01:00.")
        }
    }

    func label(zone: TimeZone = .current) -> String {
        allDay ? date.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day())
            : date.formatted(Date.ISO8601FormatStyle(timeZone: zone).year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .colon))
    }

    /// EventKit gives the last second of the last day. It wants a time in the last day.
    static func exclusiveEnd(ofLastDay end: Date, start: Date, calendar: Calendar = .current) -> Date {
        let last = max(calendar.startOfDay(for: end.addingTimeInterval(-1)), calendar.startOfDay(for: start))
        return calendar.date(byAdding: .day, value: 1, to: last) ?? end
    }

    static func lastDay(ofExclusiveEnd end: Date, calendar: Calendar = .current) -> Date { calendar.date(byAdding: .day, value: -1, to: end) ?? end }
}

struct EventChange {
    let title: String?
    let start, end: EventTime?

    init(title: String?, start: EventTime?, end: EventTime?) throws {
        if let title {
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 1024,
                  !title.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw AppleDataError("Use a title of one line, up to 1 KB.")
            }
        }
        switch (start, end) {
        case (nil, nil): break
        case (let start?, let end?):
            guard start.allDay == end.allDay, end.date > start.date else {
                throw AppleDataError("The end must be later than the start and of the same kind. The end of an all-day event is exclusive.")
            }
        default: throw AppleDataError("Give both --start and --end.")
        }
        guard title != nil || start != nil else { throw AppleDataError("Give a title or a time to change.") }
        (self.title, self.start, self.end) = (title, start, end)
    }

    /// Belongs to exactly this change of exactly this version of the event.
    func token(calendar: String, event: String?, version: [String]) -> String {
        let parts = [calendar, event ?? "", title ?? "", start?.label(zone: .gmt) ?? "", end?.label(zone: .gmt) ?? "", start?.allDay == true ? "day" : ""] + version
        let data = (try? JSONEncoder().encode(parts)) ?? Data()
        return SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// `--name value` options, switches and plain values. An unknown or repeated option is an error.
struct Arguments {
    private(set) var options: [String: [String]] = [:]
    private(set) var values: [String] = []

    init(_ raw: [String], options known: Set<String> = [], repeated: Set<String> = [], values limit: Int = 0) throws {
        var rest = raw[...]
        while let next = rest.popFirst() {
            if known.contains(next) {
                guard let value = rest.popFirst(), !value.hasPrefix("--"), options[next] == nil || repeated.contains(next) else {
                    throw AppleDataError("\(next) has no value or is there twice. See --help.")
                }
                options[next, default: []].append(value)
            } else {
                guard !next.hasPrefix("-"), values.count < limit else { throw AppleDataError("Unknown or additional argument. See --help.") }
                values.append(next)
            }
        }
    }

    subscript(_ name: String) -> String? { options[name]?.first }
}

/// Exactly one calendar for a name or an ID.
func pick<Item>(_ wanted: String, from items: [Item], id: KeyPath<Item, String>, name: KeyPath<Item, String>) throws -> Item {
    let exact = items.filter { $0[keyPath: id] == wanted }
    let found = exact.isEmpty ? items.filter { $0[keyPath: name] == wanted } : exact
    guard found.count == 1 else { throw AppleDataError("No calendar or more than one has this name. Take the ID from: apple-data calendar list") }
    return found[0]
}
