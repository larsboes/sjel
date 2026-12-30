import Foundation
import Testing
@testable import SjelKit

@MainActor @Suite struct LifeGoalTests {
    private let now = PlanDate.day("2026-12-30")!

    @Test func goalsKnowTheirNextStep() throws {
        let goals = LifeGoals(PlanSample.goals(now), tasks: PlanSample.tasks(now), now: now)
        #expect(goals.focus.map(\.title) == ["Finish the Salt Coast film", "Swim to the lighthouse"])
        let film = try #require(goals.focus.first)
        #expect(film.next?.title == "Choose the harbour shots" && film.doneCount == 1 && film.stepCount == 2)
        #expect(goals.years.map(\.title) == ["Until the end of 2027", "Some day"])
        #expect(goals.closed.map(\.title) == ["Read twelve novels"])
        // December asks about the year that ends.
        #expect(goals.ending == 2026 && goals.coming == 2027 && goals.unanswered.map(\.title) == ["Finish the Salt Coast film"])
        let may = LifeGoals(PlanSample.goals(now), tasks: [], now: PlanDate.day("2026-05-02")!)
        #expect(may.unanswered.isEmpty && may.coming == 2026)
    }

    @Test func aPictureComesFromTheBoard() throws {
        let pin = SharedRecord(id: PlanSample.id(51), name: "Harbour", revision: "1", fields: ["picture": "abc"])
        let goals = LifeGoals(PlanSample.goals(now), tasks: [], pins: [pin], now: now)
        #expect(goals.focus.first?.picture == "abc" && goals.focus.last?.picture == nil)
    }

    /// Today and the week review show the focus before the Goals page was open.
    @Test func theFirstLoadBringsTheGoals() async {
        let books = PlanBooks(RecordStore(server: URL(string: "https://sjel.example")!, folder: .temporaryDirectory.appending(path: UUID().uuidString),
                                          send: PlanSample.send([.tasks: PlanSample.tasks(now), .events: [], .goals: PlanSample.goals(now)])))
        await books.refresh()
        #expect(LifeGoals(books.goals.records, tasks: books.tasks.records, now: now).focus.count == 2)
    }

    @Test func aFourthFocusIsRefused() async throws {
        let store = RecordStore(server: URL(string: "https://sjel.example")!, folder: .temporaryDirectory.appending(path: UUID().uuidString), send: PlanSample.send([.goals: PlanSample.goals(now)]))
        let book = RecordBook(.goals, store: store)
        await book.open()
        let bread = try #require(book.records.first { $0.name.contains("rye") }.flatMap { LifeGoal($0) })
        await book.focus(bread, true, others: 3)
        #expect(book.problem != nil && book.record(bread.id)?.fields["focus"] == nil)
        book.dismiss()
        await book.focus(bread, true, others: 2)
        #expect(book.record(bread.id)?.fields["focus"]?.text == "yes")
        await book.undo()
        #expect(book.record(bread.id)?.fields["focus"]?.text != "yes")
    }

    @Test func anEventLinkIsSavedOnce() async throws {
        let store = RecordStore(server: URL(string: "https://sjel.example")!, folder: .temporaryDirectory.appending(path: UUID().uuidString), send: PlanSample.send([.events: []]))
        let page = #"<script type="application/ld+json">{"@type":"MusicEvent","name":"Tide Night","startDate":"2099-06-01T20:00"}</script>"#
        let reader = EventPageReader { request in (Data(page.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!) }
        let link = URL(string: "https://example.com/tide")!
        #expect(try await PlanBooks.addEvent(link, store: store, reader: reader).hasPrefix("Saved: Tide Night"))
        #expect(try await PlanBooks.addEvent(link, store: store, reader: reader) == "Already saved: Tide Night")
        #expect(try await store.records(.events).count == 1)
    }
}

@Suite struct MapLayerTests {
    @Test func layersHideTheirRecords() throws {
        let copy = try ExploreSnapshot.decode(ExploreSnapshot.sample(people: true), people: true)
        func kinds(_ layers: Set<MapLayer>, hosts: Bool = false, year: Int? = nil) -> Set<String> { Set(copy.results(year: year, search: "", layers: layers, onlyHosts: hosts).map(\.kind)) }
        #expect(!kinds(MapLayer.standard).contains("person") && kinds(MapLayer.standard).contains("event"))
        #expect(kinds([.people]) == ["person"] && kinds([.people], hosts: true).isEmpty)
        #expect(copy.results(year: nil, search: "", layers: [.events], now: PlanDate.day("2099-05-25")!).map(\.id) == ["event:tide"])
    }

    @Test func closePinsBecomeOneCircle() throws {
        let copy = try ExploreSnapshot.read(ExploreSnapshot.sample(), askedAt: nil)
        let pins = ExplorePins(copy: copy, results: copy.results(year: nil, search: "", layers: MapLayer.standard), path: []).markers
        #expect(ExploreClusters(pins, cell: nil).single.count == pins.count && ExploreClusters(pins, cell: 0.01).groups.isEmpty)
        let far = ExploreClusters(pins, cell: 90)
        #expect(far.single.count + far.groups.reduce(0) { $0 + $1.pins.count } == pins.count && !far.groups.isEmpty)
    }
}
