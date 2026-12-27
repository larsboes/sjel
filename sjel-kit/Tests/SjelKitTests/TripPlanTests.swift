import Foundation
@testable import SjelKit
import Testing

struct TripPlanTests {
    private let calendar = Calendar.current

    private func date(_ day: Int, month: Int = 5) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day))!
    }

    private func withVault(_ notes: [String: String], _ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "trip-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, text) in notes {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try body(root)
    }

    private let sample = [
        "Atlas/Events/Trips/Sample/Sample.md":
            "---\ntitle: Sample Coast\ndate_start: 2026-05-12\ndate_end: 2026-05-14\ncover: \"[[beach.jpg]]\"\n---\nPlan",
        "Atlas/Events/Trips/Sample/beach.jpg": "x",
        "Atlas/Events/Trips/Sample/Days/2026-05-13 Sample - Old Town.md":
            "---\ndate: 2026-05-13\nday: 2\nsources:\n  - \"[[Walls]]\"\n---\n"
            + "[[Atlas/Events/Trips/Sample/Sample|Trip]] [[Café#Menu]] then [[Walls]], [[Café]], [[Packing]], [[Hotel]]",
        "Atlas/Places/Walls.md": "---\nsummary: \"Walk the walls\"\ncoordinates: [51.5, -0.12]\ntrips: [\"[[Sample]]\"]\n---\n",
        "Atlas/Places/Café.md": "---\ncoordinates: \"51.6, -0.2\"\ntrips:\n  - \"[[Sample]]\"\n---\n",
        "Atlas/Places/Hotel.md": "---\nkind: hotel\ncoordinates:\n  - 51.4\n  - -0.1\ntrips:\n  - \"[[Sample]]\"\n---\n",
        "Atlas/Places/Central.md": "---\nkind: station\ntrips: \"[[Sample]]\"\n---\n",
        "Atlas/Places/Elsewhere.md": "---\ntrips: \"[[Other]]\"\ncoordinates: [1, 2]\n---\n",
        "Atlas/Events/Trips/Sample/Packing.md": "---\ntype: reference\n---\n[[Sample]]",
    ]

    @Test func aListTitleLeavesOutTheDate() {
        #expect(TripPlan.withoutDate("Harbour — 2026-10-25") == "Harbour")
        #expect(TripPlan.withoutDate("Fair 2026 Harbour") == "Fair 2026 Harbour")
        #expect(TripPlan.withoutDate("2026-10-25") == "2026-10-25")
    }

    @Test func readsStopsInTheOrderTheDayLinksThem() throws {
        try withVault(sample) { root in
            let trip = try #require(TripPlan.current(root: root, now: date(13), calendar: calendar))
            #expect(trip.title == "Sample Coast")
            #expect(trip.relativePath == "Atlas/Events/Trips/Sample/Sample.md")
            #expect(trip.days.map(\.date) == [date(12), date(13), date(14)])
            #expect(trip.days[1].title == "Old Town")
            #expect(trip.days[1].stops.map(\.name) == ["Café", "Walls"])
            #expect(trip.days[1].stops[1].summary == "Walk the walls")
            #expect(trip.days[1].stops[1].latitude == 51.5)
            #expect(trip.days[1].stops[1].longitude == -0.12)
            #expect(trip.days[0].stops.isEmpty)
            #expect(trip.pinned.map(\.name) == ["Hotel", "Central"])
            #expect(trip.pinned[0].longitude == -0.1)
            #expect(trip.mappedStops.map(\.name) == ["Café", "Walls", "Hotel"])
            #expect(trip.cover?.lastPathComponent == "beach.jpg")
        }
    }

    @Test func prefersTheRunningThenTheNextTripAndListsPastOnes() throws {
        func note(_ start: String, _ end: String) -> String { "---\ndate_start: \(start)\ndate_end: \(end)\n---\n" }
        try withVault([
            "Atlas/Events/Trips/Old.md": note("2026-01-01", "2026-01-03"),
            "Atlas/Events/Trips/Now.md": note("2026-05-12", "2026-05-14"),
            "Atlas/Events/Trips/Later.md": note("2026-06-01", "2026-06-02"),
            "Atlas/Events/Trips/Broken.md": note("2026-05-14", "2026-05-12"),
        ]) { root in
            func title(_ now: Date) -> String? { TripPlan.current(root: root, now: now, calendar: calendar)?.title }
            #expect(title(date(14).addingTimeInterval(80_000)) == "Now")
            #expect(title(date(15)) == "Later")
            #expect(title(date(1, month: 7)) == nil)
            #expect(TripPlan.summaries(root: root, calendar: calendar).map(\.title) == ["Later", "Now", "Old"])
            let next = try #require(TripPlan.current(root: root, now: date(15), calendar: calendar))
            #expect(next.phase(now: date(30)) == .upcoming(days: 2))
            #expect(next.phase(now: date(2, month: 6)) == .running)
            #expect(next.phase(now: date(3, month: 6)) == .past)
        }
    }

    @Test func anEmptyVaultHasNoTrip() throws {
        try withVault([:]) { #expect(TripPlan.current(root: $0) == nil) }
    }

    @Test func skipsItemsAndNotesWithoutFrontmatter() throws {
        var notes = sample
        notes["Atlas/Events/Trips/Old.md"] = "---\ntitle: Old Trip\ndate_start: 2026-01-10\ndate_end: 2026-01-12\n---\n"
        notes["Atlas/Items/Jacket.md"] = "---\ntype: item\ntrips: [\"[[Sample]]\"]\ncoordinates: [10, 20]\n---\n" + String(repeating: "x", count: 50_000)
        notes["Atlas/Places/NoFrontmatter.md"] = "Plain note mentioning [[Sample]] without YAML frontmatter."
        try withVault(notes) { root in
            let now = date(13)
            let trip = try #require(TripPlan.current(root: root, now: now, calendar: calendar))
            #expect(trip.title == "Sample Coast")
            #expect(!trip.mappedStops.contains { $0.name == "Jacket" })
            #expect(TripPlan.summaries(root: root, calendar: calendar).map(\.title) == ["Sample Coast", "Old Trip"])
        }
    }
}
