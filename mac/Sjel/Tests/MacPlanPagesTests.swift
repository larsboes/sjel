import AppKit
import RoomsKit
import RoomsUI
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// Draws the plan pages, the map and the outfits with invented records. Set `TEST_RUNNER_SJEL_SNAPSHOT_DIR` to keep the images.
@MainActor
struct MacPlanPagesTests {
    private static let server = URL(string: "https://sjel.example")!
    private func store(_ records: [RecordKind: [SharedRecord]]) -> RecordStore {
        RecordStore(server: Self.server, folder: .temporaryDirectory.appending(path: "plan-pages-\(UUID().uuidString)"), send: PlanSample.send(records))
    }

    @Test func drawsThePlanPages() async throws {
        let books = PlanBooks(store([.tasks: PlanSample.tasks(), .events: PlanSample.events(), .goals: PlanSample.goals(), .pins: [], .outfits: [], .items: OutfitSample.clothes()]))
        for book in [books.tasks, books.events, books.goals, books.pins, books.outfits] { await book.open() }
        let gear = GearModel(books.store) { $0.map { GearItem($0) } }
        await gear.load()
        #expect(gear.items.count == OutfitSample.clothes().count)
        for scheme in [ColorScheme.light, .dark] {
            try await draw(TasksPage(books.tasks, goals: books.goals.records, hour: 9, note: { _ in }), "tasks", scheme)
            try await draw(EventsPage(books.events, hour: 9), "events", scheme)
            try await draw(ReminderImportSheet(book: books.tasks, denied: true), "reminders-access", scheme)
            try await draw(WeekReviewPage(tasks: books.tasks, events: books.events, goals: books.goals.records, calendarEvents: [], hour: 9), "week", scheme)
            try await draw(GoalsPage(books, hour: 9, planned: [PlanSample.id(11): .now + 86_400], slots: { _ in AnyView(EmptyView()) }), "goals", scheme)
            try await draw(OutfitsPage(gear: gear, book: books.outfits, hour: 9), "outfits", scheme)
        }
    }

    @Test func drawsTheMap() async throws {
        let model = SavedAnswerModel(SavedAnswer<ExploreSnapshot>(server: Self.server, folder: .temporaryDirectory.appending(path: "map-\(UUID().uuidString)")) { request in
            (ExploreSnapshot.sample(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        await model.refresh()
        #expect(model.answer?.nodes.isEmpty == false)
        for scheme in [ColorScheme.light, .dark] {
            try await draw(MacMapPage(model), "map", scheme)
            try await draw(MacMapPage(model, path: ["trip:coast"]), "map-trip", scheme)
        }
    }

    @Test func drawsTheSettingsOfTheScreens() async throws {
        let name = "sjel-screens-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let choice = ScreenChoice(defaults: defaults)
        for mix in ScreenMix.allCases {
            choice.mix = mix
            for scheme in [ColorScheme.light, .dark] {
                let image = try #require(try await SecurityViewSnapshotTests.render(ScreensSettings(choice: choice).frame(height: 720), width: 620, scheme: scheme))
                #expect(TodaySnapshotTests.colors(in: image) > 8)
                try TodaySnapshotTests.save(image, as: "screens-\(mix.rawValue)-\(scheme == .dark ? "dark" : "light")")
            }
        }
    }

    private func draw(_ view: some View, _ name: String, _ scheme: ColorScheme) async throws {
        let page = NavigationStack { view }.frame(height: 760).environment(\.sjelCardOpacity, 0.6)
        let image = try #require(try await SecurityViewSnapshotTests.render(page, width: 1100, scheme: scheme))
        #expect(TodaySnapshotTests.colors(in: image) > 8, "\(name) is empty")
        try TodaySnapshotTests.save(image, as: "plan-\(name)-\(scheme == .dark ? "dark" : "light")")
    }
}
