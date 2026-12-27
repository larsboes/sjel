import Foundation
@testable import SjelKit
import Synchronization
import Testing

/// The requests that the web app tests too.
private let fixture = URL(filePath: #filePath).appending(path: "../../../../web/test/trip-change-v1.json").standardizedFileURL

/// Keeps revisions by the rules of `web/src/lib/server/trips/service.ts`. It can lose an answer after or before it saved.
private final class Homelab: Sendable {
    enum Line { case fine, losesAnswer, down, status(Int, String) }
    struct State {
        var line = Line.fine
        var revisions: [(revision: Int, summary: String, change: String?)] = [(1, "Created", nil)]
        var bodies: [[String: Any]] = []
    }
    let state = Mutex(State())
    let folder = URL.temporaryDirectory.appending(path: "trip-editor-\(UUID().uuidString)")

    func set(_ line: Line) { state.withLock { $0.line = line } }
    /// A change of another device.
    func other(_ summary: String = "Changed the time of Lighthouse") {
        state.withLock { $0.revisions.append(($0.revisions.last!.revision + 1, summary, nil)) }
    }
    var revision: Int { state.withLock { $0.revisions.last!.revision } }
    var sent: Int { state.withLock { $0.bodies.count } }
    /// A new one stands for a new start of the app.
    func editor() -> TripEditor { TripEditor(server: URL(string: "https://sjel.example")!, folder: folder, send: send) }

    @Sendable func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try state.withLock { state in
            func answer(_ status: Int, _ value: Any) -> (Data, URLResponse) {
                (try! JSONSerialization.data(withJSONObject: value), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            if case .down = state.line { throw URLError(.notConnectedToInternet) }
            guard request.httpMethod == "POST" else {
                return answer(200, state.revisions.reversed().map {
                    ["revision": $0.revision, "summary": $0.summary, "saved_at": "2030-05-01T12:05:00.123Z", "change_id": $0.change ?? NSNull()] as [String: Any]
                })
            }
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            state.bodies.append(body)
            if case .status(let status, let error) = state.line { return answer(status, ["error": error]) }
            let id = body["change_id"] as! String, now = state.revisions.last!.revision
            if !state.revisions.contains(where: { $0.change == id }) {
                guard body["base_revision"] as! Int == now else { return answer(409, ["error": "Changed."]) }
                state.revisions.append((now + 1, body["summary"] as? String ?? "Back to revision \(body["revision"]!)", id))
            }
            if case .losesAnswer = state.line { throw URLError(.networkConnectionLost) }
            return answer(200, ["revision": state.revisions.last!.revision])
        }
    }
}

private let move = [TripOperation.moveItem(itemID: "stop-0-0", dayID: "note-1")]
private extension TripEditor {
    func move(_ base: Int, _ summary: String = "Move Harbour Museum to Friday") async -> TripEditOutcome { await change("t", base: base, summary: summary, SjelKitTests.move) }
}

@Suite struct TripEditorTests {
    @Test func sendsWhatTheWebAppTests() async throws {
        let homelab = Homelab(), expected = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as! [String: [String: Any]]
        for _ in 0..<3 { homelab.other() }
        #expect(await homelab.editor().move(4) == .saved(revision: 5))
        #expect(await homelab.editor().undo("t", revision: 5) == .saved(revision: 6))
        for (body, name) in zip(homelab.state.withLock { $0.bodies }, ["change", "restore"]) {
            var body = body, wanted = expected[name]!
            #expect(UUID(uuidString: body["change_id"] as! String) != nil)
            (body["change_id"], wanted["change_id"]) = (nil, nil)
            #expect(body as NSDictionary == wanted as NSDictionary)
        }
    }

    @Test func undoGoesOnAfterARestart() async throws {
        let homelab = Homelab()
        #expect(await homelab.editor().move(1, "A") == .saved(revision: 2))
        #expect(await homelab.editor().move(2, "B") == .saved(revision: 3))
        #expect(try await homelab.editor().undoable("t", revision: 3)?.summary == "B")
        #expect(await homelab.editor().undo("t", revision: 3) == .saved(revision: 4))
        // The trip is as A left it.
        #expect(try await homelab.editor().undoable("t", revision: 4)?.summary == "A")
        #expect(await homelab.editor().undo("t", revision: 4) == .saved(revision: 5))
        #expect(homelab.state.withLock { $0.bodies.last?["revision"] as? Int } == 1)
        #expect(try await homelab.editor().undoable("t", revision: 5) == nil)
    }

    @Test func aLostAnswerIsNoConflictAndCountsOnce() async throws {
        let homelab = Homelab()
        homelab.set(.losesAnswer)
        #expect(await homelab.editor().move(1) == .unconfirmed)
        homelab.set(.down)
        #expect(try await !homelab.editor().settle("t"))
        homelab.set(.fine)
        let open = try #require(try await homelab.editor().open("t").first)
        #expect(open.state == .unconfirmed)
        #expect(await homelab.editor().again(open.id, base: 1) == .saved(revision: 2))
        #expect(homelab.revision == 2)
    }

    /// The repeated change gets the later trip as its answer. An undo at that revision would remove the other device's change.
    @Test func undoNeverTakesTheChangeOfAnotherDevice() async throws {
        let homelab = Homelab()
        homelab.set(.losesAnswer)
        _ = await homelab.editor().move(1)
        homelab.set(.fine)
        homelab.other()
        let id = try #require(try await homelab.editor().open("t").first).id
        #expect(await homelab.editor().again(id, base: 1) == .saved(revision: 2))
        #expect(try await homelab.editor().undoable("t", revision: 3) == nil)
        let sent = homelab.sent
        guard case .refused = await homelab.editor().undo("t", revision: 3) else { Issue.record("The undo went out"); return }
        #expect(homelab.sent == sent)
    }

    @Test func settleTellsSavedFromNotSaved() async throws {
        let homelab = Homelab()
        homelab.set(.losesAnswer)
        _ = await homelab.editor().move(1, "Arrived")
        homelab.set(.down)
        _ = await homelab.editor().move(2, "Did not arrive")
        homelab.set(.fine)
        #expect(try await homelab.editor().settle("t"))
        #expect(try await homelab.editor().open("t").map(\.summary) == ["Did not arrive"])
        #expect(try await homelab.editor().open("t").first?.state == .notSaved)
        #expect(try await homelab.editor().undoable("t", revision: 2)?.summary == "Arrived")
        #expect(homelab.revision == 2, "settle sends nothing")
    }

    @Test func aLostUndoCountsOnce() async throws {
        let homelab = Homelab()
        _ = await homelab.editor().move(1)
        homelab.set(.losesAnswer)
        #expect(await homelab.editor().undo("t", revision: 2) == .unconfirmed)
        #expect(try await homelab.editor().open("t").isEmpty)
        homelab.set(.fine)
        #expect(await homelab.editor().undo("t", revision: 2) == .saved(revision: 3))
        #expect(homelab.revision == 3)
    }

    @Test func aConflictShowsBothAndKeepsTheEdit() async throws {
        let homelab = Homelab()
        homelab.other()
        guard case .conflict(let conflict) = await homelab.editor().move(1) else { Issue.record("No conflict"); return }
        #expect(conflict.since.map(\.summary) == ["Changed the time of Lighthouse"])
        #expect(conflict.since.first?.savedAt != nil)
        #expect(try await homelab.editor().open("t") == [conflict.edit])
        #expect(await homelab.editor().again(conflict.edit.id, base: 2) == .saved(revision: 3))
        #expect(try await homelab.editor().open("t").isEmpty)
        let ids = homelab.state.withLock { $0.bodies.map { $0["change_id"] as! String } }
        #expect(Set(ids).count == 2, "Another base needs another ID")
    }

    @Test func aRefusalShowsTheReasonAndIsNotKept() async throws {
        let homelab = Homelab()
        // 409 without a newer revision means that the trip is closed for changes.
        for status in [422, 404, 409] {
            homelab.set(.status(status, "Reason \(status)"))
            #expect(await homelab.editor().move(1) == .refused("Reason \(status)"))
            #expect(try await homelab.editor().open("t").isEmpty)
        }
        homelab.set(.status(502, "Bad gateway"))
        #expect(await homelab.editor().move(1) == .unconfirmed)
    }

    @Test func lostAccessKeepsOnlyWhatIsNotSaved() async throws {
        let homelab = Homelab()
        _ = await homelab.editor().move(1, "Saved")
        homelab.set(.status(403, "No access."))
        #expect(await homelab.editor().move(2, "Open") == .noAccess)
        #expect(try await homelab.editor().undoable("t", revision: 2) == nil)
        #expect(try await homelab.editor().open("t").map(\.summary) == ["Open"])
        try await homelab.editor().discard(homelab.editor().open("t")[0].id)
        #expect(try await homelab.editor().open("t").isEmpty)
    }

    @Test func anUnreadableFileStaysAndNothingIsSent() async throws {
        let homelab = Homelab(), file = homelab.folder.appending(path: "trip-edits.json")
        try FileManager.default.createDirectory(at: homelab.folder, withIntermediateDirectories: true)
        try Data("{broken".utf8).write(to: file)
        guard case .refused = await homelab.editor().move(1) else { Issue.record("It was sent"); return }
        #expect(homelab.sent == 0)
        #expect(try Data(contentsOf: file) == Data("{broken".utf8))
    }

    @Test func editsGoOutInOrderAndOnlyTheLastOnesStay() async throws {
        let homelab = Homelab(), editor = homelab.editor()
        async let first = editor.move(1), second = editor.move(1)
        let outcomes = await [first, second]
        #expect(outcomes.contains(.saved(revision: 2)))
        #expect(outcomes.contains { if case .conflict = $0 { true } else { false } })
        for base in 2..<(TripEditor.kept + 4) { _ = await editor.move(base) }
        #expect(try await editor.undoable("t", revision: 3) == nil)
        #expect(try await editor.undoable("t", revision: homelab.revision) != nil)
        #expect(try await editor.open("t").count == 1)
    }

    @Test func aStopFromTheHomelabKnowsItsIDs() throws {
        let trip = try #require(try TripCopy.read(SampleTripServer.trip()).trip)
        #expect(trip.plan.days[1].stops.map(\.itemID) == ["market", "lunch"])
        #expect(trip.plan.days.map(\.dayID) == ["d0", "d1", "d2", "d3"])
    }

    @MainActor @Test func theScreenMovesAStopAndTakesItBack() async throws {
        let server = SampleTripServer(.answers(status: 200, SampleTripServer.trip())), folder = URL.temporaryDirectory.appending(path: "trip-model-\(UUID().uuidString)")
        let model = TripModel(store: server.store(folder: folder), editor: server.editor(folder: folder))
        await model.refresh()
        func stops(_ day: Int) -> [String?] { model.trip?.plan.days[day].stops.map(\.itemID) ?? [] }
        let days = try #require(model.trip?.plan.days)
        await model.move(days[1].stops[1], to: days[2])
        #expect(stops(1) == ["market"] && stops(2) == ["cliff", "lunch"])
        #expect(model.editing.justSaved && model.editing.undoable?.summary.hasPrefix("Move Lunch to ") == true)

        // After a restart, undo still works.
        let later = TripModel(store: server.store(folder: folder), editor: server.editor(folder: folder))
        await later.load { _ in TripModel.Notes() }
        #expect(later.editing.undoable != nil && !later.editing.justSaved)
        await later.undoLastEdit()
        #expect(later.trip?.plan.days[1].stops.map(\.itemID) == ["market", "lunch"])
        #expect(later.editing.undoable == nil && later.editing.problem == nil)

        // This model still shows the trip before the undo.
        await model.move(days[1].stops[0], to: days[3])
        let conflict = try #require(model.editing.conflict)
        #expect(conflict.since.map(\.revision) == [5] && stops(1) == ["market", "lunch"])
        await model.again(conflict.edit)
        #expect(stops(3) == ["market"] && model.editing.open.isEmpty)
    }

    @MainActor @Test func withoutAConnectionTheChangeStaysOpen() async throws {
        let data = SampleTripServer.trip(), server = SampleTripServer(.answers(status: 200, data))
        let model = TripModel(store: server.store(), editor: server.editor())
        await model.refresh()
        let days = try #require(model.trip?.plan.days)
        server.set(.down)
        await model.move(days[1].stops[0], to: days[2])
        #expect(model.editing.open.map(\.state) == [.unconfirmed] && model.editing.problem != nil)
        server.set(.answers(status: 200, data))
        await model.refresh()
        #expect(model.editing.open.map(\.state) == [.notSaved], "The homelab does not have it")
        await model.discard(model.editing.open[0])
        #expect(model.editing.open.isEmpty)
    }
}
