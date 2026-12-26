import Foundation

struct CalendarExportFile: Sendable {
    static let maxFiles = 30
    static let maxBytes = 4 * 1024 * 1024
    let name: String
    let data: Data

    init(name: String, data: Data) throws {
        guard data.count <= Self.maxBytes else { throw CalendarExportError.tooLarge }
        self.name = name
        self.data = data
    }

    init(url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize else { throw CalendarExportError.invalidFile }
        guard size <= Self.maxBytes else { throw CalendarExportError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try self.init(name: url.lastPathComponent, data: handle.read(upToCount: Self.maxBytes + 1) ?? Data())
    }
}

enum CalendarExportError: LocalizedError {
    case invalidFile, tooLarge, batchLimit, noEvents, selectCalendars, unavailableCalendar

    var errorDescription: String? {
        switch self {
        case .invalidFile: "Select a valid UTF-8 iCalendar (.ics) file."
        case .tooLarge: "Each calendar file must be 4 MB or smaller."
        case .batchLimit: "Compare up to 30 files and 500 events at a time."
        case .noEvents: "The selected files contain no calendar events."
        case .selectCalendars: "Select at least one connected calendar to compare against."
        case .unavailableCalendar: "A selected calendar is no longer available. Choose it again and retry."
        }
    }
}

struct CalendarExportEvent: Sendable {
    struct Schedule: Equatable, Sendable {
        let start: Date
        let end: Date
        let allDay: Bool
    }

    let fileName: String
    let title: String
    let uid: String?
    let schedule: Schedule?
    let issue: String?
    let normalizedAllDayEnd: Bool
}

struct CalendarExportCandidate: Hashable, Sendable {
    let calendarID: String
    let id: String
    let externalID: String?
    let title: String
    let start: Date
    let end: Date
    let allDay: Bool
}

struct CalendarExportResult: Sendable {
    enum Outcome: String, CaseIterable, Sendable {
        case matched = "Matched", ambiguous = "Ambiguous", notFound = "Not found", needsReview = "Needs review"
    }

    let event: CalendarExportEvent
    let outcome: Outcome
    let explanation: String

    static func summary(_ results: [Self]) -> String {
        let counts = Dictionary(grouping: results, by: \.outcome).mapValues(\.count)
        return Outcome.allCases.map { "\($0.rawValue): \(counts[$0, default: 0])" }.joined(separator: " · ")
    }
}

enum CalendarExportComparison {
    static func compare(_ events: [CalendarExportEvent], with candidates: [CalendarExportCandidate],
                        calendar: Calendar = .current) -> [CalendarExportResult] {
        let candidates = Array(Set(candidates))
        let byUID = Dictionary(grouping: candidates.compactMap { event in
            event.externalID.map { ($0, event) }
        }, by: { $0.0 }).mapValues { $0.map(\.1) }
        let byTitle = Dictionary(grouping: candidates, by: { CalendarReview.normalize($0.title) })
        return events.map { event in
            func result(_ outcome: CalendarExportResult.Outcome, _ explanation: String) -> CalendarExportResult {
                CalendarExportResult(event: event, outcome: outcome, explanation: explanation)
            }
            guard let schedule = event.schedule else { return result(.needsReview, event.issue ?? "Unsupported event.") }
            func sameSchedule(_ candidate: CalendarExportCandidate) -> Bool {
                guard candidate.allDay == schedule.allDay else { return false }
                if schedule.allDay {
                    return calendar.isDate(candidate.start, inSameDayAs: schedule.start)
                        && calendar.isDate(max(candidate.start, candidate.end.addingTimeInterval(-1)),
                                           inSameDayAs: schedule.end.addingTimeInterval(-1))
                }
                return candidate.start == schedule.start && candidate.end == schedule.end
            }
            let uidHits = event.uid.flatMap { byUID[$0] } ?? []
            let uidExact = uidHits.filter(sameSchedule)
            if uidExact.count == 1 { return result(.matched, "UID and schedule match.") }
            if uidExact.count > 1 { return result(.ambiguous, "More than one event has this UID and schedule.") }
            if !uidHits.isEmpty { return result(.ambiguous, "Found this UID in the checked dates, but the schedule differs.") }
            let title = CalendarReview.normalize(event.title)
            guard !title.isEmpty else { return result(.needsReview, "No title for a fallback match; no matching UID found.") }
            let matches = (byTitle[title] ?? []).filter(sameSchedule)
            if matches.count == 1 { return result(.matched, "Title and schedule match; UID not verified.") }
            if matches.count > 1 { return result(.ambiguous, "More than one event has this title and schedule.") }
            return result(.notFound, "No match near the exported date in the selected calendars.")
        }
    }

    static func queryDays(for events: [CalendarExportEvent], calendar: Calendar = .current) -> [Range<Date>] {
        // Fetch a small, bounded window around each distinct date (never the whole span of a sparse export).
        let days = Set(events.compactMap { $0.schedule.map { calendar.startOfDay(for: $0.start) } })
        return days.sorted().compactMap { day -> Range<Date>? in
            guard let lower = calendar.date(byAdding: .day, value: -1, to: day),
                  let upper = calendar.date(byAdding: .day, value: 2, to: day) else { return nil }
            return lower..<upper
        }.reduce(into: []) { ranges, next in
            // Limit coalescing to a week so dense imports still produce bounded EventKit queries.
            if let last = ranges.last, next.lowerBound <= last.upperBound,
               next.upperBound.timeIntervalSince(last.lowerBound) <= 7 * 86_400 {
                ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, next.upperBound)
            } else { ranges.append(next) }
        }
    }
}

enum ICalendarExport {
    private struct Property {
        let value: String
        var timeZone: String?
    }

    static func events(in files: [CalendarExportFile], timeZone: TimeZone = .current) throws -> [CalendarExportEvent] {
        guard !files.isEmpty else { throw CalendarExportError.noEvents }
        guard files.count <= CalendarExportFile.maxFiles else { throw CalendarExportError.batchLimit }
        var events: [CalendarExportEvent] = []
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        for file in files {
            try Task.checkCancellation()
            let lines = try unfold(file.data)
            var stack: [String] = []
            var props: [String: Property] = [:]
            var cancellationExport = false
            var countCalendars = 0
            var rows: [[String: Property]] = []
            for line in lines where !line.isEmpty {
                let tokens = split(line, on: ":", maxSplits: 1)
                guard tokens.count == 2 else { throw CalendarExportError.invalidFile }
                let args = split(tokens[0], on: ";")
                let key = args[0].uppercased()
                let value = tokens[1]
                switch key {
                case "BEGIN":
                    let component = value.uppercased()
                    if stack.isEmpty {
                        guard component == "VCALENDAR" else { throw CalendarExportError.invalidFile }
                        countCalendars += 1
                    }
                    stack.append(component)
                    if stack == ["VCALENDAR", "VEVENT"] { props = [:] }
                case "END":
                    guard let last = stack.last, last == value.uppercased() else { throw CalendarExportError.invalidFile }
                    if stack == ["VCALENDAR", "VEVENT"] {
                        guard events.count + rows.count < 500 else { throw CalendarExportError.batchLimit }
                        rows.append(props)
                    }
                    stack.removeLast()
                case "METHOD" where stack == ["VCALENDAR"]:
                    cancellationExport = cancellationExport || value.uppercased() == "CANCEL"
                default:
                    guard stack == ["VCALENDAR", "VEVENT"], ["SUMMARY", "UID", "DTSTART", "DTEND", "STATUS",
                        "RRULE", "RDATE", "EXDATE", "EXRULE", "RECURRENCE-ID", "DURATION"].contains(key) else { continue }
                    let tz = args.dropFirst().first(where: { $0.uppercased().hasPrefix("TZID=") }).map {
                        String($0.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    }
                    if props.updateValue(Property(value: value, timeZone: tz), forKey: key) != nil,
                       ["DTSTART", "DTEND", "SUMMARY", "UID"].contains(key) { props["DUPLICATE"] = Property(value: "") }
                }
            }
            guard countCalendars == 1, stack.isEmpty else { throw CalendarExportError.invalidFile }
            events += rows.map { event($0, in: file.name, calendar: calendar, cancelled: cancellationExport) }
        }
        guard !events.isEmpty else { throw CalendarExportError.noEvents }
        return events
    }

    private static func event(_ fields: [String: Property], in file: String, calendar: Calendar,
                              cancelled: Bool) -> CalendarExportEvent {
        let title = unescape(fields["SUMMARY"]?.value ?? "")
        let uid = fields["UID"].map { unescape($0.value) }.flatMap { $0.isEmpty ? nil : $0 }
        func unsupported(_ reason: String) -> CalendarExportEvent {
            .init(fileName: file, title: title, uid: uid, schedule: nil, issue: reason, normalizedAllDayEnd: false)
        }
        if cancelled || fields["STATUS"]?.value.uppercased() == "CANCELLED" { return unsupported("Cancelled export.") }
        if ["RRULE", "RDATE", "EXDATE", "EXRULE", "RECURRENCE-ID"].contains(where: { fields[$0] != nil }) {
            return unsupported("Recurring events and detached instances aren’t compared.")
        }
        if fields["DURATION"] != nil { return unsupported("DURATION isn’t supported; use an export with explicit end dates.") }
        guard fields["DUPLICATE"] == nil, let startProperty = fields["DTSTART"],
              let start = parse(startProperty, localZone: calendar.timeZone) else {
            return unsupported("Missing or invalid start date, or unsupported time zone.")
        }
        var end = start.date
        if let property = fields["DTEND"] {
            guard let parsed = parse(property, localZone: calendar.timeZone), parsed.allDay == start.allDay,
                  parsed.date >= start.date else { return unsupported("Invalid end date or unsupported time zone.") }
            end = parsed.date
        }
        let normalized = start.allDay && end == start.date && fields["DTEND"] != nil
        if start.allDay && end == start.date {
            guard let next = calendar.date(byAdding: .day, value: 1, to: start.date) else {
                return unsupported("Invalid all-day date.")
            }
            end = next
        }
        return .init(fileName: file, title: title, uid: uid, schedule: .init(start: start.date, end: end, allDay: start.allDay),
                     issue: nil, normalizedAllDayEnd: normalized)
    }

    private static func parse(_ property: Property, localZone: TimeZone) -> (date: Date, allDay: Bool)? {
        let value = property.value
        let allDay = value.utf8.count == 8
        let utc = value.hasSuffix("Z")
        let zone: TimeZone
        if allDay { zone = localZone }
        else if utc { zone = .gmt }
        else if let id = property.timeZone {
            guard let tz = TimeZone(identifier: id) else { return nil }
            zone = tz
        } else { zone = localZone }
        let format = allDay ? "yyyyMMdd" : utc ? "yyyyMMdd'T'HHmmss'Z'" : "yyyyMMdd'T'HHmmss"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = format
        formatter.isLenient = false
        guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
        return (date, allDay)
    }

    private static func unfold(_ data: Data) throws -> [String] {
        // Unfold before decoding UTF-8; a producer can break a line mid-codepoint.
        var bytes: [UInt8] = []
        bytes.reserveCapacity(data.count)
        let raw = Array(data)
        var i = raw.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
        while i < raw.count {
            let byte = raw[i]
            if byte == 13 || byte == 10 {
                i += byte == 13 && i + 1 < raw.count && raw[i + 1] == 10 ? 2 : 1
                if i < raw.count && (raw[i] == 32 || raw[i] == 9) { i += 1 }
                else { bytes.append(10) }
            } else {
                bytes.append(byte)
                i += 1
            }
        }
        guard let s = String(bytes: bytes, encoding: .utf8) else { throw CalendarExportError.invalidFile }
        return s.components(separatedBy: "\n")
    }

    private static func split(_ value: String, on delimiter: Character, maxSplits: Int = .max) -> [String] {
        var quoted = false
        var fields: [String] = []
        var start = value.startIndex
        for index in value.indices {
            let char = value[index]
            if char == "\"" { quoted.toggle() }
            else if !quoted && char == delimiter {
                fields.append(String(value[start..<index]))
                start = value.index(after: index)
                if fields.count == maxSplits { break }
            }
        }
        fields.append(String(value[start...]))
        return fields
    }

    private static func unescape(_ value: String) -> String {
        var result = ""
        var escaped = false
        for char in value {
            if escaped {
                switch char {
                case "n", "N": result.append("\n")
                case ",", ";", "\\": result.append(char)
                default: result.append("\\"); result.append(char)
                }
                escaped = false
            } else if char == "\\" { escaped = true }
            else { result.append(char) }
        }
        if escaped { result.append("\\") }
        return result
    }
}
