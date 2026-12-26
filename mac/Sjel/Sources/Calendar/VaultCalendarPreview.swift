import Foundation

struct VaultCalendarPreview: Sendable {
    enum Status: String, CaseIterable, Sendable {
        case present = "Already on Calendar"
        case ready = "Ready to Add"
        case review = "Needs Review"
    }

    struct Row: Identifiable, Sendable {
        let id: String
        let title: String
        let dates: String
        let status: Status
        let reason: String
    }

    private struct Note {
        let path: String
        let title: String
        let isTrip: Bool
        let start: String
        let end: String?
        let zone: String?
        let syncID: UUID?
        let allDayOptIn: Bool
    }

    private struct Schedule {
        let start: Date
        let end: Date
        let allDay: Bool

        func matches(_ event: ReviewEvent, calendar: Calendar) -> Bool {
            guard event.allDay == allDay else { return false }
            if !allDay { return event.start == start && event.end == end }
            // Calendar providers can report all-day ends either at midnight or at 23:59.
            return calendar.isDate(event.start, inSameDayAs: start)
                && calendar.isDate(event.end.addingTimeInterval(-1), inSameDayAs: end.addingTimeInterval(-1))
        }
    }

    let rows: [Row]
    let travelRows: [TravelChangeReview.Row]
    let skippedFiles: Int

    static func read(_ folder: URL, comparing review: CalendarReview, calendar: Calendar = .current) throws -> Self {
        let root = folder.standardizedFileURL
        let excluded = Set(["proposals", "assets", "identity", "credentials", "_credentials", "_private"])
        guard root.lastPathComponent == "Events", root.deletingLastPathComponent().lastPathComponent == "Atlas",
              !root.pathComponents.contains(where: { excluded.contains($0.lowercased()) }),
              !root.resolvingSymlinksInPath().pathComponents.contains(where: { excluded.contains($0.lowercased()) })
        else { throw IntakeError.wrongFolder }
        let rootValues = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink == false else { throw IntakeError.wrongFolder }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey]
        var skipped = 0
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in skipped += 1; return true })
        else { throw IntakeError.wrongFolder }

        var notes: [Note] = []
        var travelRows: [TravelChangeReview.Row] = []
        let calendarEvents = review.groups.flatMap(\.events)
        let jsonDecoder = JSONDecoder()
        for case let file as URL in files {
            if excluded.contains(file.lastPathComponent.lowercased()) {
                files.skipDescendants()
                continue
            }
            do {
                let values = try file.resourceValues(forKeys: keys)
                if values.isSymbolicLink == true {
                    files.skipDescendants()
                    continue
                }
                guard values.isRegularFile == true, file.pathExtension.lowercased() == "md" else { continue }
                if values.ubiquitousItemDownloadingStatus == .notDownloaded {
                    skipped += 1
                    continue
                }
                let relative = file.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                if let data = try handle.read(upToCount: 16_384) {
                    let markdown = String(decoding: data, as: UTF8.self)
                    if let note = parse(markdown, relative: relative, decoder: jsonDecoder) {
                        notes.append(note)
                        if note.isTrip {
                            travelRows += TravelChangeReview.compare(markdown: markdown, source: relative,
                                                                     calendarEvents: calendarEvents, range: review.range)
                        }
                    }
                }
            } catch {
                skipped += 1
            }
        }

        var dateParser = DateParser()
        let eventsByTitle = Dictionary(grouping: calendarEvents) { CalendarReview.normalize($0.title) }
        let eventsByID = Dictionary(grouping: calendarEvents.compactMap { event in
            event.vaultSyncID.map { ($0, event) }
        }, by: \.0)
        let idCounts = Dictionary(grouping: notes.compactMap(\.syncID), by: { $0 }).mapValues(\.count)
        let rows = notes.sorted {
            $0.start == $1.start ? $0.path < $1.path : $0.start < $1.start
        }.compactMap { note -> Row? in
            guard let day = dateParser.parse(String(note.start.prefix(10)), format: "yyyy-MM-dd", calendar: calendar) else {
                return nil
            }
            let dayEnd = note.end.flatMap { dateParser.parse(String($0.prefix(10)), format: "yyyy-MM-dd", calendar: calendar) }
                ?? day
            let schedule = schedule(note, calendar: calendar, parser: &dateParser)
            if let schedule {
                guard schedule.start < review.range.upperBound, schedule.end > review.range.lowerBound else { return nil }
            } else {
                guard day < review.range.upperBound, dayEnd >= review.range.lowerBound else { return nil }
            }
            let dates = note.end.map { "\(note.start) → \($0)" } ?? note.start
            func row(_ status: Status, _ reason: String) -> Row {
                Row(id: note.path, title: note.title, dates: dates, status: status, reason: reason)
            }

            let titleMatches = eventsByTitle[CalendarReview.normalize(note.title), default: []]
            let markerMatches = note.syncID.map { eventsByID[$0, default: []].map(\.1) } ?? []
            if let syncID = note.syncID, idCounts[syncID, default: 0] > 1 {
                return row(.review, "The same calendar source ID appears in more than one note.")
            }
            guard let schedule else {
                return row(.review, "Timed events need a start, an end and an explicit time zone.")
            }
            if !markerMatches.isEmpty {
                if markerMatches.count == 1 && schedule.matches(markerMatches[0], calendar: calendar) {
                    return row(.present, "Source ID and schedule match.")
                }
                return row(.review, "The source ID exists on Calendar, but has a conflicting schedule or multiple copies.")
            }
            let exact = titleMatches.filter { schedule.matches($0, calendar: calendar) }
            if exact.count == 1, exact[0].vaultSyncID == nil {
                return row(.present, "Title and schedule match. No new event proposed.")
            }
            let nearbyTitle = titleMatches.contains { calendar.isDate($0.start, inSameDayAs: schedule.start) }
            if !exact.isEmpty || nearbyTitle {
                return row(.review, "Calendar has a conflicting or duplicate match.")
            }
            guard note.syncID != nil else {
                return row(.review, "No Calendar match and no explicit calendar source ID in the note.")
            }
            if schedule.allDay && !note.allDayOptIn {
                return row(.review, "Date-only plans need explicit all-day opt-in.")
            }
            return row(.ready, "Explicit calendar source ID and complete schedule; no match in this scan.")
        }
        return Self(rows: rows, travelRows: travelRows.sorted { $0.id < $1.id }, skippedFiles: skipped)
    }

    private static func parse(_ text: String, relative: String, decoder: JSONDecoder) -> Note? {
        let lines = text.split(whereSeparator: \.isNewline)
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return nil }
        let fields = Set(["type", "status", "kind", "title", "date_start", "date_end",
                          "calendar_sync_id", "calendar_time_zone", "calendar_all_day"])
        var values: [String: String] = [:]
        for line in lines[1..<end] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            guard fields.contains(key) else { continue }
            guard values[key] == nil else { return nil }
            let raw = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if raw.hasPrefix("\"") && raw.hasSuffix("\""),
               let value = try? decoder.decode(String.self, from: Data(raw.utf8)) {
                values[key] = value
            } else if raw.hasPrefix("'"), raw.hasSuffix("'"), raw.count >= 2 {
                values[key] = raw.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
            } else {
                values[key] = raw
            }
        }
        guard values["type"] == "event", values["status"] == "planned",
              let start = values["date_start"], !start.isEmpty else { return nil }
        let name = (relative as NSString).lastPathComponent
        let fallback = (name as NSString).deletingPathExtension
        let title = values["title"].flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        return Note(path: relative, title: title, isTrip: values["kind"] == "trip", start: start, end: values["date_end"],
                    zone: values["calendar_time_zone"],
                    syncID: values["calendar_sync_id"].flatMap(UUID.init(uuidString:)),
                    allDayOptIn: values["calendar_all_day"] == "true")
    }

    private static func schedule(_ note: Note, calendar: Calendar, parser: inout DateParser) -> Schedule? {
        if let start = parser.parse(note.start, format: "yyyy-MM-dd", calendar: calendar),
           let last = parser.parse(note.end ?? note.start, format: "yyyy-MM-dd", calendar: calendar),
           last >= start, let end = calendar.date(byAdding: .day, value: 1, to: last) {
            return Schedule(start: start, end: end, allDay: true)
        }
        var zoned = Calendar(identifier: .gregorian)
        guard let name = note.zone, let zone = TimeZone(identifier: name), let endText = note.end else { return nil }
        zoned.timeZone = zone
        guard let start = unambiguousTime(note.start, calendar: zoned, parser: &parser),
              let end = unambiguousTime(endText, calendar: zoned, parser: &parser), end > start else { return nil }
        return Schedule(start: start, end: end, allDay: false)
    }

    private static func unambiguousTime(_ text: String, calendar: Calendar, parser: inout DateParser) -> Date? {
        guard let date = parser.parse(text, format: "yyyy-MM-dd'T'HH:mm", calendar: calendar) else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let before = calendar.startOfDay(for: date).addingTimeInterval(-1)
        let first = calendar.nextDate(after: before, matching: parts, matchingPolicy: .strict, repeatedTimePolicy: .first)
        let last = calendar.nextDate(after: before, matching: parts, matchingPolicy: .strict, repeatedTimePolicy: .last)
        return first == date && last == date ? date : nil
    }

    private struct DateParser {
        private struct Key: Hashable {
            let format: String
            let timeZoneID: String
        }

        private var formatters: [Key: DateFormatter] = [:]

        mutating func parse(_ text: String, format: String, calendar: Calendar) -> Date? {
            let key = Key(format: format, timeZoneID: calendar.timeZone.identifier)
            let formatter: DateFormatter
            if let existing = formatters[key] {
                formatter = existing
            } else {
                let created = DateFormatter()
                created.locale = Locale(identifier: "en_US_POSIX")
                var gregorian = Calendar(identifier: .gregorian)
                gregorian.timeZone = calendar.timeZone
                created.calendar = gregorian
                created.timeZone = gregorian.timeZone
                created.dateFormat = format
                formatters[key] = created
                formatter = created
            }
            guard let date = formatter.date(from: text), formatter.string(from: date) == text else { return nil }
            return date
        }
    }

    private enum IntakeError: LocalizedError {
        case wrongFolder
        var errorDescription: String? { "Choose the Atlas/Events folder inside your Obsidian vault." }
    }
}
