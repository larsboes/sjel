import AppKit
import SjelKit
import SoundscapeKit
import SwiftUI
import Testing
@testable import Sjel

@MainActor
struct TripViewTests {
    /// An invented trip on disk loads with its legs and stops, and draws.
    @Test static func loadsAndDrawsATripFromTheVault() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "trip-view-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = [
            "Atlas/Events/Trips/Sample Coast.md": """
            ---
            title: Sample Coast
            date_start: 2031-05-12
            date_end: 2031-05-14
            ---
            | Train | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |
            |---|---|---|---|---|---|
            | ICE 100 | Alpha | Beta | 2031-05-12T10:41+02:00 | 2031-05-12T12:59+02:00 | |
            """,
            "Atlas/Events/Trips/2031-05-12 Sample - Old Town.md": "---\nday: 1\ndate: 2031-05-12\n---\n[[Sample Coast]] [[Old Town Walls]] [[Lighthouse Café]]\n",
            "Atlas/Places/Old Town Walls.md": "---\nsummary: Walk the walls\ncoordinates: [54.32, 10.13]\ntrips: \"[[Sample Coast]]\"\n---\n",
            "Atlas/Places/Lighthouse Café.md": "---\ntrips: \"[[Sample Coast]]\"\n---\n",
            "Atlas/Places/Harbour Hotel.md": "---\nkind: hotel\ncoordinates: [54.31, 10.14]\ntrips: \"[[Sample Coast]]\"\n---\n",
        ]
        for (path, text) in notes {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        let trips = TripModel(store: nil)
        await trips.load(root: root)
        let trip = try #require(trips.trip)
        #expect(trip.homelabID == nil)
        #expect(trip.legs.map(\.code) == ["ICE 100"])
        #expect(trip.legs.next(now: .distantFuture) == nil)
        #expect(trip.day(nil)?.stops.map(\.name) == ["Old Town Walls", "Lighthouse Café"])
        #expect(trip.day(trip.plan.days[2].date)?.stops.isEmpty == true)

        let live = BookedLegLiveStatus(code: "ICE 100", delayMin: 12, cancelled: false, platform: "7", platformChanged: true, zugbindungLifted: false)
        try draw(trip, notice: nil, live: live, as: "trip-vault")
    }

    /// The homelab owns the trip. The vault adds only the tickets, and its old plan is no stand-in.
    @Test static func showsTheHomelabTripAndItsAge() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "trip-view-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let note = root.appending(path: "Atlas/Events/Trips/Old plan.md")
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        let day = { (days: Double) in Date.now.addingTimeInterval(days * 86400).formatted(.iso8601.year().month().day()) }
        try Data("---\ntitle: Old plan\ndate_start: \(day(-1))\ndate_end: \(day(3))\n---\n".utf8).write(to: note)

        let server = SampleTripServer(.down), trips = TripModel(store: server.store())
        await trips.load(root: root)
        await trips.refresh()
        #expect(trips.trip == nil, "The old notes must not replace the homelab")
        #expect(trips.notice()?.hasPrefix("No trip is saved on this Mac yet.") == true)

        server.set(.answers(status: 200, SampleTripServer.trip(savedAt: .now.addingTimeInterval(-30 * 3600))))
        await trips.refresh()
        server.set(.down)
        await trips.refresh()
        let trip = try #require(trips.trip)
        #expect(trip.plan.title == "Salt Coast")
        #expect(trip.homelabID == "00000000-0000-4000-8000-0000000000aa")
        #expect(trips.notice()?.hasPrefix("Saved ") == true)
        let ticket = TripLeg(BookedLeg(id: "t", mode: .train, tripName: "Ticket", noteRelativePath: "T.md", code: "RE 5", origin: "Alpha", destination: "Beta",
                                       departs: .now.addingTimeInterval(9 * 86400), arrives: .now.addingTimeInterval(9.1 * 86400)))
        try draw(trip, notice: trips.notice(), live: nil, others: [ticket], as: "trip-homelab")
    }

    /// Trip, Today, Ask Sjel and the widget show one plan.
    @Test static func allReadersGetTheSameTrip() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "trip-readers-\(UUID())")
        let suite = "trip-readers-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        // The old note of the same trip names an earlier train. No reader may show it.
        let vault = folder.appending(path: "vault"), note = vault.appending(path: "Atlas/Events/Trips/Old plan.md")
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        func iso(_ days: Double) -> String { Date.now.addingTimeInterval(days * 86400).formatted(.iso8601) }
        try Data("""
        ---
        title: Old plan
        sjel_id: 00000000-0000-4000-8000-0000000000aa
        date_start: \(iso(1).prefix(10))
        date_end: \(iso(4).prefix(10))
        ---
        | Train | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |
        |---|---|---|---|---|---|
        | ICE 900 | Alpha | Beta | \(iso(1)) | \(iso(1.1)) | |

        """.utf8).write(to: note)

        let server = SampleTripServer(.answers(status: 200, SampleTripServer.trip(startsIn: 3)))
        let trips = TripModel(store: server.store(folder: folder.appending(path: "copy")))
        await trips.load(root: vault)
        await trips.refresh()
        let next = try #require(trips.trip?.legs.next())
        #expect(next.code == "ZZ 101")

        let player = SoundscapePlayer(
            presetStore: .init(fileURL: folder.appending(path: "presets.json")), sharedStore: .init(fileURL: folder.appending(path: "shared.json")),
            profileStore: .init(fileURL: folder.appending(path: "profile.json")), defaults: defaults
        )
        let sleep = SleepCycleController(logStore: .init(fileURL: folder.appending(path: "nights.json")), defaults: defaults)
        let today = TodayDashboardView(fixture: TodayFixture(trips: trips), soundscape: player, sleep: sleep,
                                       finance: FinanceOverviewStore { .failure(.toolMissing) })
        #expect(today.nextLeg == next)
        #expect(TodayDashboardView.polledLeg(next.id, isWindowVisible: true) == next.id)
        #expect(TodayDashboardView.polledLeg(next.id, isWindowVisible: false) == nil, "No request while nobody sees the answer")
        #expect(today.momentContext.nextDeparture?.detail == "ZZ 101")
        #expect(today.momentContext.nextDeparture?.start == next.time.starts)

        let answers = [await MacOnDeviceIntelligence.assistantReply(for: "When is my next trip?", vaultRoot: vault, trips: trips),
                       await MacOnDeviceIntelligence.dailyBrief(vaultRoot: vault, trips: trips)]
        for answer in answers {
            #expect(answer.text.contains("Next trip: ZZ 101 (Example City → Salt Coast) on \(next.dayText)"), "\(answer.text)")
            #expect(!answer.text.contains("ICE 900"))
        }

        let widget = folder.appending(path: "widget")
        try FileManager.default.createDirectory(at: widget, withIntermediateDirectories: true)
        SjelTripSnapshot(commuteSummary: "Bus 5").save(customDirectory: widget)
        SjelTripSnapshot.publish(trips.legs.nextDeparture(), customDirectory: widget)
        let shown = SjelTripSnapshot.load(customDirectory: widget)
        #expect(shown.code == "ZZ 101")
        #expect(shown.origin == "Example City")
        #expect(shown.destination == "Salt Coast")
        #expect(shown.departs == next.time.starts)
        #expect(shown.isFlight)
        #expect(shown.commuteSummary == "Bus 5", "Only the leg changes")

        // Without a trip and a ticket, no reader keeps the old plan.
        server.set(.answers(status: 200, Data(#"{"schema": 1, "saved_at": 1901275200000, "trip": null}"#.utf8)))
        try FileManager.default.removeItem(at: note)
        await trips.load(root: vault)
        await trips.refresh()
        #expect(trips.trip == nil)
        #expect(await MacOnDeviceIntelligence.dailyBrief(vaultRoot: vault, trips: trips).text.contains("No upcoming legs"))
        SjelTripSnapshot.publish(trips.legs.nextDeparture(), customDirectory: widget)
        #expect(SjelTripSnapshot.load(customDirectory: widget).code == nil)
    }

    private static func draw(_ trip: LoadedTrip, notice: String?, live: BookedLegLiveStatus?, others: [TripLeg] = [], as name: String) throws {
        for scheme in [ColorScheme.light, .dark] {
            let page = TripPage(trip: trip, notice: notice, live: live, routes: DayRoutes(), others: others, selection: .constant(nil), stop: .constant("Old Town Walls"),
                                usesShorterOrder: .constant(false))
            let renderer = ImageRenderer(content: page.content.padding().frame(width: 580).background(SjelSurface.canvas).environment(\.colorScheme, scheme))
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            #expect(image.height > 500)
            if let folder = ProcessInfo.processInfo.environment["SJEL_SNAPSHOT_DIR"] {
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: URL(filePath: folder).appending(path: "\(name)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
    }
}
