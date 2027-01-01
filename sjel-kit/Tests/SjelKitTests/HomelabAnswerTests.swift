import Foundation
import Synchronization
import Testing
@testable import SjelKit

/// The examples and cases that the web app tests too.
private func example(_ name: String) throws -> Data {
    try Data(contentsOf: URL(filePath: #filePath).appending(path: "../../../../web/test/phone/\(name).json").standardizedFileURL)
}

/// Stands in for the web app. It never opens a connection.
private final class SampleServer: Sendable {
    let state: Mutex<(status: Int, body: Data?, requests: [URLRequest])>
    init(_ body: Data?, status: Int = 200) { state = Mutex((status, body, [])) }
    func set(_ body: Data?, status: Int = 200) { state.withLock { ($0.status, $0.body) = (status, body) } }
    var requests: [URLRequest] { state.withLock { $0.requests } }
    @Sendable func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try state.withLock { state in
            state.requests.append(request)
            guard let body = state.body else { throw URLError(.networkConnectionLost) }
            return (body, HTTPURLResponse(url: request.url!, statusCode: state.status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

private let server = URL(string: "https://sjel.example")!

@Suite struct SavedAnswerTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "answers-\(UUID().uuidString)")
    private var file: URL { folder.appending(path: "projects.json") }
    private func store(_ sample: SampleServer) -> SavedAnswer<HomelabProjects> { SavedAnswer(server: server, folder: folder, send: sample.send) }

    @Test func onlyACompleteAnswerReplacesTheCopy() async throws {
        let body = try example("projects"), sample = SampleServer(body), first = store(sample)
        #expect(await first.saved() == nil)
        let answer = try await first.refresh()
        #expect(sample.requests.map { $0.url?.absoluteString } == ["https://sjel.example/api/projects"])

        let refused: [(Data?, Int, HomelabFailure)] = [
            (nil, 200, .unreachable), (Data("<html>Hotel</html>".utf8), 200, .unreachable), (body, 502, .unreachable),
            (Data(#"{"schema":2,"saved_at":1,"sources":[],"projects":[]}"#.utf8), 200, .unsupported), (Data(#"{"schema":1,"saved_at":1}"#.utf8), 200, .unsupported)
        ]
        for (data, status, failure) in refused {
            sample.set(data, status: status)
            await #expect(throws: failure) { try await first.refresh() }
            #expect(await first.saved() == answer)
            #expect(await store(sample).saved() == answer)
        }
        #expect(answer.isOld(now: answer.savedAt + 25 * 3600))
        #expect(!answer.isOld(now: answer.savedAt + 23 * 3600))
    }

    @Test func aRefusalDeletesTheCopy() async throws {
        let sample = SampleServer(try example("projects")), store = store(sample)
        _ = try await store.refresh()
        #expect(FileManager.default.fileExists(atPath: file.path))
        sample.set(Data(#"{"error":"This device has no access."}"#.utf8), status: 403)
        await #expect(throws: HomelabFailure.noAccess) { try await store.refresh() }
        #expect(await store.saved() == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func anUnreadableCopyCountsAsNone() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: file)
        #expect(await store(SampleServer(nil)).saved() == nil)
    }
}

/// The rules that every saved answer keeps, with each kind of content.
@Suite struct EverySavedAnswerTests {
    private static let trip = Data(#"{"schema":1,"saved_at":1901275200000,"trip":null}"#.utf8)
    private let folder = URL.temporaryDirectory.appending(path: "every-\(UUID().uuidString)")

    @Test func projects() async throws { try await check(HomelabProjects.self, example("projects")) }
    @Test func hours() async throws { try await check(PlanHours.self, SampleHomelabServer.hours()) }
    @Test func trip() async throws { try await check(TripCopy.self, Self.trip) }
    @Test func today() async throws { try await check(TodayFeed.self, TodayFeed.encoder.encode(TodayFeed(savedAt: Date(timeIntervalSince1970: 1_893_484_800)))) }

    private func check<Answer: HomelabAnswer & Equatable>(_: Answer.Type, _ body: Data) async throws {
        let sample = SampleServer(body), files = FileManager.default
        func store() -> SavedAnswer<Answer> { SavedAnswer(server: server, folder: folder, send: sample.send) }
        let first = store(), file = folder.appending(path: Answer.fileName)
        let answer = try await first.refresh()
        #expect(sample.requests.map { $0.url?.path() } == ["/" + Answer.path])

        // A redirect is not followed, so it arrives as the answer.
        let refused: [(Data?, Int, HomelabFailure)] = [
            (nil, 200, .unreachable), (body, 302, .unreachable), (body, 502, .unreachable), (Data("<html>Hotel</html>".utf8), 200, .unreachable),
            (Data(#"{"schema":2}"#.utf8), 200, .unsupported), (Data(#"{"schema":1}"#.utf8), 200, .unsupported)
        ]
        for (data, status, failure) in refused {
            sample.set(data, status: status)
            await #expect(throws: failure) { try await first.refresh() }
            #expect(await first.saved() == answer)
        }

        // The folder takes no change: a refusal hides the copy, and a new answer shows.
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        sample.set(Data(), status: 403)
        await #expect(throws: HomelabFailure.notSaved) { try await first.refresh() }
        #expect(await first.saved() == nil)
        #expect(files.fileExists(atPath: file.path))
        sample.set(body)
        await #expect(throws: HomelabFailure.notSaved) { try await first.refresh() }
        #expect(await first.saved() == answer)

        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        sample.set(Data(), status: 403)
        await #expect(throws: HomelabFailure.noAccess) { try await first.refresh() }
        #expect(await first.saved() == nil)
        #expect(!files.fileExists(atPath: file.path))
        sample.set(body)
        #expect(try await first.refresh() == answer)
        #expect(await store().saved() == answer)
    }
}

@Suite struct HomelabProjectsTests {
    private func read(_ json: String) throws -> HomelabProjects { try HomelabProjects.read(Data(json.utf8), askedAt: nil) }

    @Test func theExampleOfTheWebAppHasEveryPart() throws {
        let answer = try HomelabProjects.read(example("projects"), askedAt: nil)
        #expect(answer.savedAt == Date(timeIntervalSince1970: 1_909_130_400))
        #expect(answer.sources.map(\.state) == [.old, .ok, .old, .ok])
        #expect(answer.sources[2].at == nil)
        let auto = try #require(answer.projects.last)
        #expect([auto.name, auto.title, auto.group] == ["own/auto", "auto", "own"])
        #expect(auto.updates?.map(\.needsYou) == [true, false])
        #expect(auto.findings?.items.first?.fixedIn == ["1.0.1"])
        #expect(auto.tasks?.first?.due == "2030-06-30")
        #expect(auto.policy == "manual")
        #expect(answer.security?.fixes.map(\.id) == ["alpha@2.0.0"])
        #expect(answer.security?.automatic == 1)
        #expect(answer.findings.map(\.place) == ["own/auto", "own/auto", "brew/delta"])
        #expect(answer.projects[0].updates == [] && answer.projects[1].updates == nil)
    }

    @Test func eachLevelShowsMore() throws {
        let answer = try HomelabProjects.read(example("projects"), askedAt: nil)
        #expect(answer.glance == "1 needs you")
        #expect(answer.short().projects.map(\.name) == ["own/auto"])
        #expect(answer.short(limit: 0).hidden == 1)
        #expect(answer.groups().map(\.name) == ["clients", "Vault", "own"])
        #expect(answer.groups(search: " AU own").flatMap(\.projects).map(\.name) == ["own/auto"])
        #expect(answer.groups(filter: .tasks).map(\.name) == ["Vault", "own"])
        #expect(answer.groups(filter: .updates).map(\.name) == ["own"])
    }

    @Test func newFieldsAndStatesAreFineAndNothingNeedsNoLine() throws {
        let answer = try read(#"""
        {"schema":1,"saved_at":0,"new":{"a":[1]},"sources":[{"name":"moon","label":"Moon","state":"full","at":5}],
         "projects":[{"name":"tool","group":"","technologies":0,"packages":0,"policy":"","updates":null,"findings":null,"tasks":null,"mood":"calm"}]}
        """#)
        #expect(answer.sources.map(\.state) == [.unreadable])
        #expect(answer.glance == nil && answer.security == nil && answer.otherFindings == nil)
        #expect(answer.short().projects.isEmpty)
    }
}

@Suite struct DecisionControlTests {
    private let confirm = TodayFeed.Answer(id: "confirm", label: "Confirm")
    private var decision: TodayFeed.Decision { .init(id: "a", title: "New", answers: [confirm], evidence: "e1") }

    @Test func itSendsTheEvidenceThatTheOwnerSaw() async throws {
        let sample = SampleServer(Data(#"{"answer":"confirm"}"#.utf8)), control = DecisionControl(server: server, send: sample.send)
        try await control.send(confirm, to: decision)
        try await control.send(nil, to: decision)
        let requests = sample.requests
        #expect(requests.map { $0.url?.path() } == ["/api/decisions/answers", "/api/decisions/answers"])
        #expect(requests.allSatisfy { $0.httpMethod == "POST" && $0.value(forHTTPHeaderField: "X-Sjel") == "1" })
        let bodies = try requests.map { try #require(JSONSerialization.jsonObject(with: $0.httpBody!) as? NSDictionary) }
        #expect(bodies == [["id": "a", "evidence": "e1", "answer": "confirm"], ["id": "a", "evidence": "e1", "answer": NSNull()]])
    }

    @Test func eachProblemHasItsWords() async {
        let answers: [(String?, Int, TodayFeed.Answer?, DecisionControl.Problem)] = [
            ("{}", 409, confirm, .changed), ("{}", 409, nil, .applied), ("{}", 403, confirm, .noAccess), ("{}", 500, confirm, .failed),
            ("<html>", 200, confirm, .offline), (nil, 200, confirm, .offline)
        ]
        for (body, status, answer, problem) in answers {
            let sample = SampleServer(body.map { Data($0.utf8) }, status: status)
            await #expect(throws: problem) { try await DecisionControl(server: server, send: sample.send).send(answer, to: decision) }
        }
        let sample = SampleServer(Data("{}".utf8))
        await #expect(throws: DecisionControl.Problem.changed) { try await DecisionControl(server: server, send: sample.send).send(confirm, to: .init(id: "a", title: "Old")) }
        #expect(sample.requests.isEmpty)
    }
}

@Suite struct HomelabSearchTests {
    @Test func theRankingIsThatOfTheWebApp() throws {
        struct Cases: Decodable {
            struct Case: Decodable { let search: String; let found: [[RecordValue]] }
            let entries: [HomelabSearch.Row]
            let cases: [Case]
        }
        let shared = try JSONDecoder().decode(Cases.self, from: example("search-cases")), entries = shared.entries.compactMap(\.entry)
        #expect(entries.count == shared.entries.count && shared.cases.count > 20)
        for one in shared.cases {
            let found = HomelabSearch.find(entries, one.search).map { group in
                [RecordValue.text(group.kind.rawValue)] + group.entries.map { .whole(entries.firstIndex(of: $0)!) }
            }
            #expect(found == one.found, "\(one.search)")
        }
    }

    @Test func unknownKindsAndActionsAreLeftOut() throws {
        let answer = try HomelabSearch.read(Data(#"""
        {"schema":1,"saved_at":1909130400000,"entries":[
         {"kind":"action","title":"New lamp","detail":"","href":"/gear#new"},{"kind":"person","title":"Lamp Person","detail":"","href":"/people/x"},
         {"kind":"item","title":"Lamp","detail":"Light","href":"/gear/lamp%201","more":"brass","new":1},
         {"kind":"project","title":"own/lamp-kit","detail":"","href":"/projects/own/lamp-kit"}]}
        """#.utf8), askedAt: nil)
        #expect(answer.find("lamp").map(\.kind) == [.item, .project])
        #expect(answer.entries.map(\.recordID) == ["lamp 1", "own/lamp-kit"])
        #expect(answer.find("brass").first?.entries.first?.title == "Lamp")
        #expect(answer.savedAt == Date(timeIntervalSince1970: 1_909_130_400))
    }
}

/// Reads the web app with invented data. `sjel-kit/README.md#homelab` has the commands. It sends no action.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SJEL_RECORDS_SERVER"] != nil)) struct HomelabServerTests {
    @Test func theRunningWebAppAnswersInTheseFormats() async throws {
        let address = try #require(ProcessInfo.processInfo.environment["SJEL_RECORDS_SERVER"].flatMap(URL.init))
        try #require(address.host() == "127.0.0.1")
        let folder = FileManager.default.temporaryDirectory.appending(path: "live-\(UUID().uuidString)")
        let projects = try await SavedAnswer<HomelabProjects>(server: address, folder: folder).refresh()
        #expect(projects.projects.contains { $0.name == "own/auto" })
        let search = try await SavedAnswer<HomelabSearch>(server: address, folder: folder).refresh()
        #expect(search.find("salt house").first?.entries.first?.title == "Salt House")
        let map = try await SavedAnswer<HomelabMap>(server: address, folder: folder).refresh()
        #expect(!map.neighbours(of: "project:own/auto").isEmpty)
        let tools = try await SavedAnswer<HomelabTools>(server: address, folder: folder).refresh()
        #expect(tools.technology("Alpha/UI")?.findings.isEmpty == false)
    }
}
