import Foundation
import Synchronization
import Testing
@testable import SjelKit

@Suite struct RecordStoreTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "records-\(UUID().uuidString)")
    private static let lamp = SharedRecord(id: "a", name: "Lamp", revision: "1", fields: ["location": .text("[[Rooms/Hall]]"), "size": .text("L")])
    private static let desk = SharedRecord(id: "b", name: "Desk", revision: "1", fields: ["width_cm": .whole(120)])

    private func store(_ server: SampleRecordServer) -> RecordStore {
        RecordStore(server: URL(string: "https://sjel.example")!, folder: folder, send: server.send)
    }
    private func loaded(_ server: SampleRecordServer) async throws -> RecordStore {
        let store = store(server)
        try await store.refresh(.items)
        return store
    }

    @Test func theCopyOpensWithoutAConnectionAndLoadsOnlyWhatChanged() async throws {
        let server = SampleRecordServer(Self.lamp, Self.desk), first = try await loaded(server)
        try await first.refresh(.items)
        #expect(server.state.withLock { $0.notModified } == 1)

        server.set { $0.line = .down }
        let later = store(server)
        #expect(try await later.records(.items).map(\.name) == ["Desk", "Lamp"])
        #expect(await later.canEdit(.items))
        await #expect(throws: RecordStore.Failure.unreachable) { try await later.refresh(.items) }
        #expect(try await later.records(.items).count == 2)
        #expect(try await later.records(.people).isEmpty)
    }

    @Test func aListOfChangesUpdatesTheCopyAndARefusedOneLoadsEverything() async throws {
        // Each answer of the web app in turn: everything, the changes, nothing new, no list of changes, everything.
        let answers: [(Int, String, String)] = [
            (200, "s1", #"{"schema":1,"cursor":5,"editable":true,"records":[{"id":"a","name":"Lamp","revision":"1","fields":{},"text":""},{"id":"b","name":"Desk","revision":"1","fields":{},"text":""},{"id":"c","name":"Chair","revision":"1","fields":{},"text":""}]}"#),
            (200, "s2", #"{"schema":1,"delta":true,"cursor":9,"editable":true,"changed":[{"id":"a","name":"Light","revision":"2","fields":{"later":"kept"},"text":""},{"id":"d","name":"Shelf","revision":"1","fields":{},"text":""}],"deleted":["b"]}"#),
            (304, "s2", ""),
            (410, "", #"{"error":"Load the full list."}"#),
            (200, "s3", #"{"schema":1,"cursor":2,"editable":true,"records":[{"id":"e","name":"Stool","revision":"1","fields":{},"text":""}]}"#),
        ]
        let asked = Mutex([(query: String?, state: String?)]())
        func store() -> RecordStore {
            RecordStore(server: URL(string: "https://sjel.example")!, folder: folder) { request in
                let (status, state, body) = asked.withLock { asked in
                    asked.append((request.url?.query(), request.value(forHTTPHeaderField: "If-None-Match")))
                    return answers[asked.count - 1]
                }
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["ETag": state])!)
            }
        }
        let first = store()
        try await first.refresh(.items)
        try await first.refresh(.items)
        #expect(try await first.records(.items).map(\.name) == ["Chair", "Light", "Shelf"])

        // A restart reads the merged copy with its place in the history.
        let later = store()
        #expect(try await later.records(.items).first { $0.id == "a" }?.fields["later"]?.text == "kept")
        try await later.refresh(.items)
        #expect(try await later.records(.items).count == 3)
        try await later.refresh(.items)
        #expect(try await later.records(.items).map(\.name) == ["Stool"])
        #expect(asked.withLock { $0.map(\.query) } == [nil, "since=5", "since=9", "since=9", nil])
        #expect(asked.withLock { $0.map(\.state) } == [nil, "s1", "s2", "s2", "s2"])
    }

    @Test func aChangeOfSeveralRecordsIsAllOrNothing() async throws {
        let server = SampleRecordServer(Self.lamp, Self.desk), store = try await loaded(server)
        let place: [String: RecordValue] = ["location": .text("Attic")]
        #expect(try await store.change(.items, [RecordChange(Self.lamp, values: place), RecordChange(Self.desk, values: place)]) == .saved(batch: "b"))
        #expect(try await store.records(.items).map { $0.fields["location"]?.text } == ["Attic", "Attic"])

        // Another device moved the desk, so the lamp stays too.
        let shown = try await store.records(.items)
        server.change("b", place.mapValues { _ in .text("Cellar") })
        await #expect(throws: RecordStore.Failure.stale) {
            try await store.change(.items, shown.map { RecordChange($0, values: ["location": .text("Hall")]) })
        }
        #expect(server.record("a")?.fields["location"]?.text == "Attic")
    }

    @Test func changesOfTwoDevicesInOtherFieldsAreBothKept() async throws {
        let server = SampleRecordServer(Self.lamp), store = try await loaded(server)
        server.change("a", ["size": .text("XL")])
        #expect(try await store.change(.items, [RecordChange(Self.lamp, values: ["location": .text("Attic")])]) == .saved(batch: "b"))
        let lamp = try #require(try await store.records(.items).first)
        #expect(lamp.fields["size"]?.text == "XL")
        #expect(lamp.fields["location"]?.text == "Attic")
    }

    @Test func aChangeWithoutAConnectionShowsAtOnceAndGoesOutLater() async throws {
        let server = SampleRecordServer(Self.lamp), store = try await loaded(server)
        server.set { $0.line = .down }
        #expect(try await store.change(.items, [RecordChange(Self.lamp, values: ["location": .text("Attic"), "size": .text("")])]) == .waiting)
        let shown = try #require(try await store.records(.items).first)
        #expect(shown.fields["location"]?.text == "Attic")
        #expect(shown.fields["size"] == nil)
        #expect(try await store.change(.items, [RecordChange(shown, values: ["location": .text("Cellar")])]) == .waiting)
        #expect(try await store.waitingCount() == 1)

        // After a restart, and with a change of another device in another field.
        server.set { $0.line = .up }
        server.change("a", ["color": .text("red")])
        let later = self.store(server)
        try await later.refresh(.items)
        #expect(try await later.waitingCount() == 0)
        #expect(try await later.problems().isEmpty)
        #expect(server.record("a")?.fields.mapValues(\.text) == ["location": "Cellar", "color": "red"])
    }

    @Test func aWaitingChangeNeverOverwritesTheSameFieldOfAnotherDevice() async throws {
        let server = SampleRecordServer(Self.lamp, Self.desk), store = try await loaded(server)
        server.set { $0.line = .down }
        _ = try await store.change(.items, [RecordChange(Self.lamp, values: ["location": .text("Attic")]),
                                            RecordChange(Self.desk, values: ["width_cm": .text("140")])])
        server.set { $0.line = .up }
        server.change("a", ["location": .text("Cellar")])
        try await store.refresh(.items)
        #expect(server.record("a")?.fields["location"]?.text == "Cellar")
        #expect(server.record("b")?.fields["width_cm"] == .whole(140))
        let problem = try #require(try await store.problems().first)
        #expect(problem.change.record.name == "Lamp")
        #expect(try await store.waitingCount() == 0)
        try await store.dismissProblem(problem.id)
        #expect(try await store.problems().isEmpty)
    }

    @Test func aLostAnswerSavesNothingTwice() async throws {
        let server = SampleRecordServer(Self.lamp), store = try await loaded(server)
        server.set { $0.line = .losesAnswers }
        #expect(try await store.change(.items, [RecordChange(Self.lamp, values: ["location": .text("Attic")])]) == .waiting)
        #expect(try await store.add(.items, name: "Chair", values: ["status": .text("owned")]) == .waiting)
        // The chair changes before the phone hears that it exists.
        let chair = try #require(try await store.records(.items).first { $0.name == "Chair" })
        server.set { $0.line = .down }
        #expect(try await store.change(.items, [RecordChange(chair, values: ["size": .text("M")])]) == .waiting)
        server.set { $0.line = .up }
        try await store.refresh(.items)
        #expect(try await store.problems().isEmpty)
        #expect(try await store.records(.items).map(\.name) == ["Chair", "Lamp"])
        #expect(server.state.withLock { $0.records.count } == 2)
        #expect(server.record(chair.id)?.fields["size"]?.text == "M")
    }

    @Test func aRefusedChangeSaysWhyAndDoesNotWait() async throws {
        let server = SampleRecordServer(Self.lamp), store = try await loaded(server)
        await #expect(throws: RecordStore.Failure.refused("Weight must be a whole number.")) {
            try await store.change(.items, [RecordChange(Self.lamp, values: ["weight_g": .text("heavy")])])
        }
        await #expect(throws: RecordStore.Failure.refused("This name is taken.")) { try await store.add(.items, name: "Lamp", values: [:]) }
        #expect(try await store.waitingCount() == 0)

        server.set { $0.editable = false }
        try await store.refresh(.items)
        await #expect(throws: RecordStore.Failure.readOnly) { try await store.change(.items, [RecordChange(Self.lamp, name: "Light")]) }
    }

    @Test func aNewerFormatKeepsTheOldCopyAndABrokenOutboxIsNeverReplaced() async throws {
        let server = SampleRecordServer(Self.lamp), store = try await loaded(server)
        server.set { $0.schema = 2 }
        server.change("a", ["size": .text("S")])
        await #expect(throws: RecordStore.Failure.newerFormat) { try await store.refresh(.items) }
        #expect(try await store.records(.items).first?.fields["size"]?.text == "L")

        server.set { $0.line = .down }
        let outbox = folder.appending(path: "outbox.json")
        try Data("{".utf8).write(to: outbox)
        await #expect(throws: (any Error).self) { try await store.change(.items, [RecordChange(Self.lamp, name: "Light")]) }
        #expect(try Data(contentsOf: outbox) == Data("{".utf8))
    }
}

private let testServer = ProcessInfo.processInfo.environment["SJEL_RECORDS_SERVER"].flatMap { URL(string: $0) }

/// The same store against the real web app. `sjel-kit/README.md` says how to start it with sample data.
@Suite(.serialized, .enabled(if: testServer != nil)) struct RecordStoreServerTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "records-\(UUID().uuidString)")
    private let server: URL

    init() throws {
        server = try #require(testServer)
        try #require(server.host() == "127.0.0.1")
    }

    @Test func theWebAppAnswersAsTheStoreExpects() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = RecordStore(server: server, folder: folder)
        for kind in RecordKind.allCases { try await store.refresh(kind) }
        #expect(try await store.records(.people).isEmpty == false)

        let repository = "example/\(UUID().uuidString.lowercased())"
        let link = SharedItem(kind: .reading, text: "Example", link: URL(string: "https://github.com/\(repository)"), reason: "Compare its output")
        #expect(try await store.saveReading(link) == nil)
        #expect(try await store.saveReading(link) == link.name)
        let again = SharedItem(kind: .reading, text: "Another title", link: URL(string: "https://github.com/\(repository.uppercased()).git"), reason: "Check its licence")
        #expect(try await store.saveReading(again) == link.name)
        try await store.refresh(.reading)
        let saved = try #require(try await store.records(.reading).first { $0.id == link.id.uuidString.lowercased() })
        #expect(saved.fields["reason"] == "Compare its output")
        if case .list(let captures) = saved.fields["captures"] { #expect(captures.count == 2) }
        else { Issue.record("Missing sources for the two shares") }

        let name = "Contract \(UUID().uuidString.prefix(8))", id = UUID()
        #expect(try await store.add(.items, name: name, values: ["weight_g": .text("120"), "trip_types": .words(["city"])], id: id) != .waiting)
        #expect(try await store.add(.items, name: name, values: ["weight_g": .text("120"), "trip_types": .words(["city"])], id: id) == .saved(batch: ""))
        let item = try #require(try await store.records(.items).first { $0.name == name })
        #expect(item.fields["weight_g"] == .whole(120))
        #expect(item.fields["trip_types"]?.words == ["city"])

        guard case .saved(let batch) = try await store.change(.items, [RecordChange(item, values: ["container": .text("Oak Shelf")])]) else {
            Issue.record("The change waits"); return
        }
        // From the old version: another field is added, the same field is refused.
        _ = try await store.change(.items, [RecordChange(item, values: ["brand": .text("Lumo")])])
        await #expect(throws: RecordStore.Failure.stale) {
            try await store.change(.items, [RecordChange(item, values: ["container": .text("Attic Box")])])
        }
        let now = try #require(try await store.records(.items).first { $0.name == name })
        #expect(RecordValue.linkTarget(now.fields["container"]?.text ?? "") == "Oak Shelf")
        #expect(now.fields["brand"]?.text == "Lumo")
        // The brand came later, so the undo of the first change keeps the item.
        #expect(try await store.undo(.items, batch: batch) == 1)
        await #expect(throws: RecordStore.Failure.refused("Weight must be a whole number.")) {
            try await store.change(.items, [RecordChange(now, values: ["weight_g": .text("heavy")])])
        }
    }

    /// `SampleHomelabServer` imitates some of these answers. This keeps the readers right when the web app changes one.
    @Test func everyAnswerOfTheWebAppFitsItsReader() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        func read<Answer: HomelabAnswer>(_: Answer.Type) async throws -> Answer {
            try await SavedAnswer<Answer>(server: server, folder: folder).refresh()
        }
        let projects = try await read(HomelabProjects.self)
        #expect(projects.projects.contains { $0.name == "own/auto" })
        let search = try await read(HomelabSearch.self)
        #expect(search.find("salt house").first?.entries.first?.title == "Salt House")
        let map = try await read(HomelabMap.self)
        #expect(!map.neighbours(of: "project:own/auto").isEmpty)
        let tools = try await read(HomelabTools.self)
        #expect(tools.technology("Alpha/UI")?.findings.isEmpty == false)
        let hours = try await read(PlanHours.self)
        #expect(hours.knowsWork)
        let first = try #require(hours.days.first)
        #expect(hours.ranges(.free, on: first.date)?.isEmpty == false)
        _ = try await (read(HomelabMapScreen.self), read(TodayFeed.self), read(TripCopy.self), read(ExploreSnapshot.self))
    }
}
