import Foundation
import Synchronization
import Testing
@testable import SjelKit

/// Answers of an invented web app.
private final class FeedServer: Sendable {
    let answer = Mutex<(status: Int, body: Data)?>(nil)
    let requests = Mutex(0)

    func reply(_ feed: TodayFeed) throws {
        let body = try TodayFeed.encoder.encode(feed)
        answer.withLock { $0 = (200, body) }
    }
    func reply(_ status: Int, _ text: String) { answer.withLock { $0 = (status, Data(text.utf8)) } }
    func goOffline() { answer.withLock { $0 = nil } }

    var send: RecordStore.Send {
        { request in
            #expect(request.url?.path() == "/api/today" && request.httpMethod == "GET")
            self.requests.withLock { $0 += 1 }
            guard let answer = self.answer.withLock({ $0 }), let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: nil)
            else { throw URLError(.notConnectedToInternet) }
            return (answer.body, response)
        }
    }
}

@Suite("Today feed")
struct TodayFeedTests {
    private let file = URL.temporaryDirectory.appending(path: "today-\(UUID().uuidString)/today.json")
    private let server = FeedServer()
    private var store: SavedAnswer<TodayFeed> { SavedAnswer<TodayFeed>(server: URL(string: "https://sjel.example")!, file: file, send: server.send) }
    private let start = Date(timeIntervalSince1970: 1_893_484_800)

    @Test("Reads the example of the web app")
    func contract() throws {
        let example = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../web/src/routes/api/today/today-v1.json")
        let feed = try TodayFeed.read(Data(contentsOf: example), askedAt: nil)
        #expect(feed.savedAt == start)
        #expect(feed.nightly?.items == ["web"] && feed.nightly?.at == start.addingTimeInterval(-6 * 3600))
        #expect(feed.calendar.items?.map(\.allDay) == [true, false])
        #expect(feed.calendar.date == "2030-01-01")
        #expect(feed.tasks.count == 14 && feed.tasks.items?.first?.due == "2029-12-31")
        #expect(feed.tasks.items?.first?.url?.scheme == "obsidian")
        #expect(feed.decisions.state == .old && feed.decisions.partial == true && feed.decisions.items?.first?.urgent == true)
        #expect(feed.decisions.items?.map { $0.answers?.map(\.id) } == [["confirm"], nil])
        #expect(feed.jobs.items?.first?.endedAt == Date(timeIntervalSince1970: 1_893_484_200))
        #expect(feed.nodes.items?.map(\.state) == ["on", "off"])
        #expect(feed.services.failed == 1 && feed.services.backups.map(\.old) == [false, true])
    }

    @Test("An answered decision leaves the list and the count, and only one with evidence can be answered")
    func answered() {
        let one = TodayFeed.Decision(id: "a", title: "New", answers: [.init(id: "confirm", label: "Confirm")], evidence: "e")
        let feed = TodayFeed(savedAt: start, decisions: .init(at: start, items: [one, .init(id: "b", title: "Update")], count: 9))
        let left = feed.hiding(decisions: ["a", "gone"])
        #expect(left.decisions.items?.map(\.id) == ["b"] && left.decisions.count == 8)
        #expect(feed.hiding(decisions: ["gone"]) == feed)
        let board = TodayBoard(context: MomentContext(now: start, place: .away), feed: feed)
        #expect(board.needs.filter { $0.question != nil }.map(\.id) == ["a"])
    }

    @Test("A first use without a connection has nothing, and an answer stays on the device")
    func offline() async throws {
        #expect(await store.saved() == nil)
        await #expect(throws: HomelabFailure.unreachable) { try await store.refresh() }
        #expect(await store.saved() == nil)

        let feed = TodayFeed(savedAt: start, tasks: .init(at: start, items: [.init(title: "Order seeds", project: "Garden")]))
        try server.reply(feed)
        #expect(try await store.refresh() == feed)
        server.goOffline()
        await #expect(throws: HomelabFailure.unreachable) { try await store.refresh() }
        #expect(await store.saved() == feed)
    }

    @Test("A newer format, a login page and an error keep the saved answer")
    func unsupported() async throws {
        let feed = TodayFeed(savedAt: start)
        try server.reply(feed)
        _ = try await store.refresh()
        server.reply(200, #"{"schema": 2, "saved_at": "tomorrow"}"#)
        await #expect(throws: HomelabFailure.unsupported) { try await store.refresh() }
        server.reply(200, #"{"schema": 1}"#)
        await #expect(throws: HomelabFailure.unsupported) { try await store.refresh() }
        for (status, text) in [(200, "<html>Sign in</html>"), (502, "{}")] {
            server.reply(status, text)
            await #expect(throws: HomelabFailure.unreachable) { try await store.refresh() }
        }
        #expect(await store.saved() == feed)
    }

    @Test("A refusal deletes the saved answer")
    func refused() async throws {
        try server.reply(TodayFeed(savedAt: start))
        _ = try await store.refresh()
        server.reply(403, #"{"error": "This device has no access."}"#)
        await #expect(throws: HomelabFailure.noAccess) { try await store.refresh() }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("A source without data keeps its saved items as old ones, and an empty list replaces them")
    func merge() async throws {
        let task = TodayFeed.Task(title: "Order seeds", project: "Garden")
        let job = TodayFeed.Job(id: "1", title: "own/app build")
        try server.reply(TodayFeed(savedAt: start, tasks: .init(at: start, items: [task]), jobs: .init(at: start, items: [job]),
                                   nodes: .init(at: start, items: [.init(name: "alpha")])))
        _ = try await store.refresh()
        try server.reply(TodayFeed(savedAt: start + 600, jobs: .init(at: start + 600, items: [])))
        let feed = try await store.refresh()
        #expect(feed.tasks == .init(state: .old, at: start, items: [task]))
        #expect(feed.jobs.items == [])
        #expect(feed.nodes.items == nil, "Old figures of a machine say nothing")
        #expect(await store.saved() == feed)
    }

    @Test("A task names its note only for a task folder of the vault, and a finished one leaves the list and the count")
    func finishedTasks() {
        func task(_ file: String) -> TodayFeed.Task { .init(title: file, project: "P", url: URL(string: "obsidian://open?vault=Sample&file=\(file)")) }
        #expect(task("Projects%2FGarden%2FTasks%2FOrder%20seeds.md").note == "Projects/Garden/Tasks/Order seeds.md")
        for bad in ["Projects%2FGarden%2FNotes%2FA.md", "Projects%2FTasks%2FA.md", "Areas%2FGarden%2FTasks%2FA.md", "Projects%2FG%2F..%2FTasks%2FA.md", "Projects%2FG%2FTasks%2F.A.md", "Projects%2FG%2FTasks%2FA.txt", "%2FProjects%2FG%2FTasks%2FA.md"] {
            #expect(task(bad).note == nil, "\(bad)")
        }
        #expect(TodayFeed.Task(title: "A", project: "P", url: URL(string: "https://example.org?file=Projects/G/Tasks/A.md")).note == nil)
        let first = task("a"), second = task("b")
        let feed = TodayFeed(savedAt: .now, tasks: .init(items: [first, second], count: 14))
        #expect(feed.hiding(tasks: [first.id]).tasks.items == [second])
        #expect(feed.hiding(tasks: [first.id]).tasks.count == 13)
        #expect(feed.hiding(tasks: ["other"]) == feed)
    }

    @Test("Asks at most every few minutes, sooner after a failure, and shares one request") @MainActor
    func pace() async throws {
        let model = TodayFeedModel(store)
        func count() -> Int { server.requests.withLock { $0 } }
        await model.refreshIfOld(now: start)
        #expect(model.problem == .unreachable && model.feed == nil && !model.isStarting && count() == 1)
        await model.refreshIfOld(now: start + 10)
        #expect(count() == 1)
        try server.reply(TodayFeed(savedAt: start))
        await model.refreshIfOld(now: start + TodayFeedModel.retryAge)
        #expect(model.problem == nil && model.feed != nil && count() == 2)
        await model.refreshIfOld(now: start + 200)
        #expect(count() == 2)
        await model.refreshIfOld(now: start + 30 + TodayFeedModel.maxAge)
        #expect(count() == 3)
        async let one: Void = model.refresh(), two: Void = model.refresh()
        _ = await (one, two)
        #expect(count() == 4)
    }

    @Test("Without an address it never asks") @MainActor
    func noServer() async {
        let model = TodayFeedModel(nil)
        await model.refreshIfOld()
        #expect(!model.hasServer && model.feed == nil && model.problem == nil && !model.isStarting)
    }
}
