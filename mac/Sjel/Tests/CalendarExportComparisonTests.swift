import Foundation
import Testing
@testable import Sjel

enum CalendarExportComparisonTests {
    @Test static func main() throws {
        let zone = TimeZone(identifier: "Europe/Berlin")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func file(_ events: String) throws -> CalendarExportFile {
            try CalendarExportFile(name: "test.ics", data: Data("BEGIN:VCALENDAR\nVERSION:2.0\n\(events)\nEND:VCALENDAR\n".utf8))
        }
        let testInput = try file("""
        BEGIN:VEVENT
        UID:fixture-early
        SUMMARY:Research\\, archive
        DTSTART;VALUE=DATE:20260503
        DTEND;VALUE=DATE:20260503
        BEGIN:VALARM
        SUMMARY:Ignored alarm
        END:VALARM
        END:VEVENT
        BEGIN:VEVENT
        UID:fixture-late
        SUMMARY:Planning meet
         ing
        DTSTART;TZID="Europe/Berlin":20270329T100000
        DTEND;TZID=Europe/Berlin:20270329T110000
        END:VEVENT
        BEGIN:VEVENT
        UID:fixture-utc
        SUMMARY:UTC meeting
        DTSTART:20270329T080000Z
        DTEND:20270329T090000Z
        END:VEVENT
        BEGIN:VEVENT
        UID:fixture-recurring
        DTSTART:20270329T080000Z
        RRULE:FREQ=WEEKLY
        END:VEVENT
        BEGIN:VEVENT
        DTSTART;TZID=Custom-TZ:20270329T100000
        END:VEVENT
        BEGIN:VEVENT
        STATUS:CANCELLED
        DTSTART:20270329T080000Z
        END:VEVENT
        BEGIN:VEVENT
        DTSTART;VALUE=DATE:20270230
        END:VEVENT
        """)
        let events = try ICalendarExport.events(in: [testInput], timeZone: zone)
        #expect(events.count == 7 && events[0].title == "Research, archive")
        #expect(events[0].schedule?.allDay == true && events[0].normalizedAllDayEnd)
        #expect(events[1].title == "Planning meeting" && events[1].schedule == events[2].schedule)
        #expect(events[3...].allSatisfy { $0.schedule == nil })
        let windows = CalendarExportComparison.queryDays(for: events, calendar: calendar)
        #expect(windows.count == 2 && windows.allSatisfy { $0.upperBound.timeIntervalSince($0.lowerBound) <= 4 * 86_400 })
        #expect(windows[0].upperBound < windows[1].lowerBound)

        func candidate(_ event: CalendarExportEvent, id: String, account: String = "google", uid: String? = nil,
                       title: String? = nil, shift: TimeInterval = 0) -> CalendarExportCandidate {
            let s = event.schedule!
            return .init(calendarID: account, id: id, externalID: uid, title: title ?? event.title,
                         start: s.start.addingTimeInterval(shift), end: s.end.addingTimeInterval(shift), allDay: s.allDay)
        }
        let strong = candidate(events[0], id: "first", uid: "fixture-early", title: "Updated title")
        let weak = candidate(events[1], id: "second", title: "  Planning   MEETING ")
        let duplicate = candidate(events[1], id: "third", account: "other")
        let shifted = candidate(events[2], id: "fourth", uid: "fixture-utc", shift: 120)
        let results = CalendarExportComparison.compare(events, with: [strong, strong, weak, duplicate, shifted], calendar: calendar)
        #expect(results.map(\.outcome) == [.matched, .ambiguous, .ambiguous, .needsReview, .needsReview, .needsReview, .needsReview])
        let reduced = CalendarExportComparison.compare(events, with: [weak], calendar: calendar)
        #expect(reduced[0].outcome == .notFound && reduced[1].outcome == .matched)
        #expect(CalendarExportResult.summary(reduced) == "Matched: 1 · Ambiguous: 0 · Not found: 2 · Needs review: 4")

        let foldedUTF8 = Data("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nSUMMARY:Caf".utf8)
            + Data([0xc3, 13, 10, 32, 0xa9])
            + Data("\r\nDTSTART;VALUE=DATE:20261124\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n".utf8)
        let foldedFile = try CalendarExportFile(name: "folded.ics", data: foldedUTF8)
        let folded = try ICalendarExport.events(in: [foldedFile], timeZone: zone)
        #expect(folded[0].title == "Café" && !folded[0].normalizedAllDayEnd)
        do {
            _ = try ICalendarExport.events(in: [try .init(name: "bad.ics", data: Data("not calendar data".utf8))])
            preconditionFailure("Invalid file was accepted")
        } catch CalendarExportError.invalidFile {}
        print("Passed calendar export parsing, time zones, sparse date windows, and match classification (no live Calendar access).")
    }
}
