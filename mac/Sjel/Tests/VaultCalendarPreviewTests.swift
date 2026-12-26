import Foundation
import Testing
@testable import Sjel

enum VaultCalendarPreviewTests {
    @Test static func main() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let parser = ISO8601DateFormatter()
        func utc(_ value: String) -> Date { parser.date(from: value)! }
        let range = CalendarReview.window(from: utc("2026-10-20T12:00:00Z"), calendar: local)

        let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = base.appending(path: "Atlas/Events", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        func note(_ file: String, start: String, end: String? = nil, title: String? = nil,
                  zone: String? = nil, id: UUID? = nil, allDay: Bool = false,
                  status: String = "planned", type: String = "event") throws {
            var fields = ["type: \(type)", "status: \(status)", "date_start: \(start)"]
            if let end { fields.append("date_end: \(end)") }
            if let title { fields.append("title: '\(title)'") }
            if let zone { fields.append("calendar_time_zone: \(zone)") }
            if let id { fields.append("calendar_sync_id: \(id.uuidString)") }
            if allDay { fields.append("calendar_all_day: true") }
            let path = folder.appending(path: file + ".md")
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ("---\n" + fields.joined(separator: "\n") + "\n---\nnotes that should not be parsed")
                .write(to: path, atomically: false, encoding: .utf8)
        }

        let zone = "Europe/Berlin"
        let ready = UUID()
        let duplicate = UUID()
        let linked = UUID()
        let drift = UUID()
        try note("Trips/London/London", start: "2026-12-05", end: "2026-12-08")
        try note("Appointment", start: "2026-11-01T11:00", end: "2026-11-01T12:00", zone: zone, id: ready)
        try note("No opt-in", start: "2026-11-02", id: UUID())
        try note("Full day", start: "2026-11-02", id: UUID(), allDay: true)
        try note("No end", start: "2026-11-01T11:00", zone: zone, id: UUID())
        try note("DST fold", start: "2026-10-25T02:30", end: "2026-10-25T04:00", zone: zone, id: UUID())
        try note("No zone", start: "2026-11-01T11:00", end: "2026-11-01T12:00", id: UUID())
        try note("ID 1", start: "2026-11-01", id: duplicate, allDay: true)
        try note("ID 2", start: "2026-11-02", id: duplicate, allDay: true)
        try note("New title", start: "2026-11-02", id: linked, allDay: true)
        try note("Drift", start: "2026-11-02T11:00", end: "2026-11-02T12:00", zone: zone, id: drift)
        try note("Duplicate schedule", start: "2026-11-02", id: UUID(), allDay: true)
        try note("Proposals/Do not read", start: "2026-11-02", id: UUID(), allDay: true)
        try note("_private/Gated", start: "2026-11-02", id: UUID(), allDay: true)
        try note("Ignore status", start: "2026-11-02", id: UUID(), allDay: true, status: "proposed")
        try note("Ignore task", start: "2026-11-02", id: UUID(), allDay: true, type: "task")
        try note("Outside", start: "2027-02-01", id: UUID(), allDay: true)
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "Linked.md"),
                                                  withDestinationURL: folder.appending(path: "_private/Gated.md"))

        let source = ReviewCalendar(id: "a", title: "Personal", accountID: "google", account: "Google", writable: true)
        func event(_ id: String, _ title: String, start: String, end: String, allDay: Bool, marker: UUID? = nil) -> ReviewEvent {
            let begin = utc(start)
            return ReviewEvent(id: .init(calendarID: "a", itemID: id, occurrence: begin), title: title,
                               start: begin, end: utc(end), allDay: allDay, isPersonalOneOff: true, vaultSyncID: marker)
        }
        let review = CalendarReview(range: range, calendars: [source], events: [
            event("a", "  LONDON ", start: "2026-12-04T23:00:00Z", end: "2026-12-08T22:59:00Z", allDay: true),
            event("b", "Previous title", start: "2026-11-01T23:00:00Z", end: "2026-11-02T23:00:00Z", allDay: true, marker: linked),
            event("c", "Old timing", start: "2026-11-02T09:00:00Z", end: "2026-11-02T10:00:00Z", allDay: false, marker: drift),
            event("d", "Duplicate schedule", start: "2026-11-01T23:00:00Z", end: "2026-11-02T23:00:00Z", allDay: true),
            event("e", "Duplicate schedule", start: "2026-11-01T23:00:00Z", end: "2026-11-02T23:00:00Z", allDay: true)
        ])
        let preview = try VaultCalendarPreview.read(folder, comparing: review, calendar: local)
        let byName = Dictionary(uniqueKeysWithValues: preview.rows.map { ($0.title, $0.status) })
        #expect(preview.skippedFiles == 0)
        #expect(byName == [
            "London": .present, "Appointment": .ready, "Full day": .ready, "No opt-in": .review,
            "No end": .review, "DST fold": .review, "No zone": .review, "ID 1": .review, "ID 2": .review,
            "New title": .present, "Drift": .review, "Duplicate schedule": .review
        ], "Unexpected classifications: \(byName)")
        do {
            _ = try VaultCalendarPreview.read(base, comparing: review, calendar: local)
            preconditionFailure("Accepted broad folder")
        } catch {}
        print("Passed Obsidian preview tests for title/ID matches, scope, explicit opt-ins, DST and conflicts.")
    }
}
