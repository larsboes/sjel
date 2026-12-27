import SjelKit
import SwiftUI
import WidgetKit
import XCTest
@testable import Sjel

/// The homelab trip beside the notes of an invented vault.
@MainActor
final class TripModelTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws { root = .temporaryDirectory.appending(path: "trip-model-\(UUID())") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// The trip on 23 June is over by its note. Its `sjel_id` is the ID of the sample trip.
    private func vault() throws -> Vault {
        let day = TripDate.string(.now.addingTimeInterval(2 * 86400))
        let end = TripDate.string(.now.addingTimeInterval(2 * 86400 + 7200))
        let table = { (code: String) in "\(LegMode.train.header)\n|---|---|---|---|---|---|\n| \(code) | Alpha | Beta | \(day) | \(end) | |\n" }
        for (path, text) in [
            "Atlas/Events/Trips/Old.md": "---\ntitle: Old plan\nsjel_id: 00000000-0000-4000-8000-0000000000aa\ndate_start: 2026-06-20\ndate_end: 2026-06-23\n---\n\(table("ICE 900"))",
            "Atlas/Events/Trips/Past.md": "---\ntitle: Past\ndate_start: 2026-05-20\ndate_end: 2026-05-23\n---\n",
            "Atlas/Events/Trips/Ticket.md": "---\ntype: trip\n---\n\(table("RE 5"))",
        ] {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        setenv("SJEL_VAULT", root.path, 1)
        defer { unsetenv("SJEL_VAULT") }
        return Vault()
    }

    func testTheHomelabOwnsTheTripAndTheVaultAddsOnlyTickets() async throws {
        let before = try vault(), note = root.appending(path: "Atlas/Events/Trips/Old.md"), text = try Data(contentsOf: note)
        let trips = TripModel(store: SampleTripServer(.answers(status: 200, SampleTripServer.trip())).store())
        await trips.load(vault: before)
        XCTAssertNil(trips.trip)
        await trips.refresh()
        XCTAssertEqual(trips.trip?.plan.title, "Salt Coast")
        XCTAssertFalse(trips.legs.contains { $0.code == "ICE 900" }, "The old note must not add its legs")
        XCTAssertTrue(trips.legs.contains { $0.code == "RE 5" })
        XCTAssertEqual(trips.past.map(\.title), ["Past"], "The old note of the trip on screen is not a past trip")
        XCTAssertNil(trips.notice())

        // Arriving with a homelab leg writes no note.
        let leg = try XCTUnwrap(trips.trip?.legs.first?.booked)
        try VaultTripStore.appendLiveLog(vault: before, leg: leg, line: "- x")
        XCTAssertEqual(try Data(contentsOf: note), text)
    }

    func testTheFirstUseOfflineAndAReconnection() async throws {
        let server = SampleTripServer(.down), trips = TripModel(store: server.store()), vault = try vault()
        await trips.load(vault: vault)
        await trips.refresh()
        XCTAssertNil(trips.trip, "An old note is no stand-in for the homelab")
        XCTAssertTrue(trips.notice()?.hasPrefix("No trip is saved") == true)
        server.set(.answers(status: 200, SampleTripServer.trip()))
        await trips.refresh()
        XCTAssertNotNil(trips.trip)
        XCTAssertNil(trips.notice())
        server.set(.down)
        await trips.refresh()
        XCTAssertNotNil(trips.trip)
        XCTAssertTrue(trips.notice()?.hasPrefix("Saved") == true)
        server.set(.answers(status: 403, Data()))
        await trips.refresh()
        XCTAssertNil(trips.trip)
        XCTAssertFalse(trips.snapshot(live: nil, now: .now).legs.contains { $0.savedAt != nil }, "The widget must lose the trip too")
    }

    func testACopyWhoseTripIsOverShowsNothing() async throws {
        let trips = TripModel(store: SampleTripServer(.answers(status: 200, SampleTripServer.trip(startsIn: -9))).store())
        await trips.refresh()
        XCTAssertNotNil(trips.copy?.trip)
        XCTAssertNil(trips.trip)
        XCTAssertTrue(trips.legs.isEmpty)
    }

    func testWakeBeforeArrivalUsesTheBookedModeAndSkipsExpiredTimers() {
        let now = Date.now
        for mode in LegMode.allCases {
            let leg = BookedLeg(id: "test", mode: mode, tripName: "Example", noteRelativePath: nil,
                                code: "A", origin: "North", destination: "South", departs: now,
                                arrives: now.addingTimeInterval(3600), coachSeat: nil)
            let minutes = mode == .flight ? 30 : 50
            XCTAssertEqual(HeadphoneAlarmView.wakeMinutes(for: leg, now: now), minutes)
            XCTAssertNil(HeadphoneAlarmView.wakeMinutes(for: leg, now: now.addingTimeInterval(Double(minutes * 60))))
        }
    }

    /// Draws each widget size. With `SJEL_SNAPSHOT_DIR`, the pictures go there.
    func testTheWidgetDrawsInEachSize() throws {
        let now = Date.now
        func leg(zone: String?, live: Bool) -> NextLegSnapshot.Moment {
            let leg = BookedLeg(id: "a", mode: .flight, tripName: "Salt Coast", noteRelativePath: nil, code: "ZZ 101", origin: "Example City",
                                destination: "Salt Coast", departs: now.addingTimeInterval(3000), arrives: now.addingTimeInterval(11000), coachSeat: "Seat 12A",
                                departsZone: TimeZone(identifier: "Europe/Berlin"), arrivesZone: zone.flatMap(TimeZone.init(identifier:)))
            let status = BookedLegLiveStatus(code: "ZZ 101", delayMin: 12, cancelled: false, platform: "B4", platformChanged: false, zugbindungLifted: false)
            return NextLegSnapshot([TripLeg(leg, stay: "Harbour Hotel", isFromHomelab: true)], savedAt: live ? now : now.addingTimeInterval(-3 * 86400),
                                   live: live ? status : nil, now: now).timeline(now: now)[0]
        }
        let states = ["live": leg(zone: "Europe/Lisbon", live: true), "old": leg(zone: "Europe/Lisbon", live: false), "none": NextLegSnapshot().timeline(now: now)[0]]
        let sizes: [(String, WidgetFamily, CGSize)] = [
            ("small", .systemSmall, CGSize(width: 170, height: 170)), ("medium", .systemMedium, CGSize(width: 364, height: 170)),
            ("rectangular", .accessoryRectangular, CGSize(width: 172, height: 76)),
        ]
        for (state, moment) in states {
            for (name, family, size) in sizes {
                for scheme in [ColorScheme.light, .dark] {
                    let pad: CGFloat = family == .accessoryRectangular ? 2 : 16
                    let renderer = ImageRenderer(content: NextLegWidgetView(moment, testFamily: family).padding(pad).frame(width: size.width, height: size.height)
                        .background { SjelWidgetBackdrop(accent: .teal) }.environment(\.colorScheme, scheme))
                    renderer.scale = 3
                    let image = try XCTUnwrap(renderer.uiImage)
                    XCTAssertEqual(image.size, size)
                    if let folder = ProcessInfo.processInfo.environment["SJEL_SNAPSHOT_DIR"] {
                        try image.pngData()?.write(to: URL(filePath: folder).appending(path: "widget-\(name)-\(state)-\(scheme == .dark ? "dark" : "light").png"))
                    }
                }
            }
        }
    }
}
