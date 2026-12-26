import Foundation
import Testing
@testable import HomelabKit

/// Records every request and answers from a table. No request leaves the process.
final class StubTransport: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    let answer: @Sendable (URLRequest) -> (Int, Data)

    init(_ answer: @escaping @Sendable (URLRequest) -> (Int, Data)) {
        self.answer = answer
    }

    var requests: [URLRequest] { lock.withLock { log } }
    var writes: [URLRequest] { requests.filter { $0.httpMethod != "GET" } }

    var send: HTTPTransport {
        { [self] request in
            lock.withLock { log.append(request) }
            let (status, data) = answer(request)
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

extension URLRequest {
    var json: [String: Any] { (try? JSONSerialization.jsonObject(with: httpBody ?? Data())) as? [String: Any] ?? [:] }
    func route(_ method: String, _ suffix: String) -> Bool {
        httpMethod == method && url!.path().hasSuffix(suffix)
    }
}

@Suite struct TOMLEditTests {
    /// The shape of the homelab repository's `nodes.toml` on 2026-12-21, with made-up IDs.
    static let file = """
    tailnet = "example.ts.net"   # suffix

    [nodes.node-a.containers.app]
    env = { URL = "https://example:3010" }

    [nodes.node-a.minecraft]
    horizon_auto_start = false    # start manually for game nights
    horizon_mods = ["appleskin_plus", "zoom"]   # .hmod files; clients need the same set
    max_players = 8
    difficulty = "normal"
    view_distance = 8              # chunks the server loads
    max_view_distance = 32         # Horizon: already saved chunks
    simulation_distance = 4        # chunks around players that tick
    motd = "a # is text"   # not the comment
    whitelist = { "Alpha_1" = "11111111-1111-4111-8111-111111111111" }  # player name = UUID

    [nodes.node-a.minecraft.vm]   # game VM
    enable = true

    [nodes.node-b]
    """
    static let table = "nodes.node-a.minecraft"

    @Test func readsTheValues() throws {
        let document = TOMLDocument(Self.file)
        #expect(try document.value("max_players", in: Self.table) == .integer(8))
        #expect(try document.value("view_distance", in: Self.table) == .integer(8))
        #expect(try document.value("motd", in: Self.table) == .string("a # is text"))
        #expect(try document.value("horizon_mods", in: Self.table) == .array([.string("appleskin_plus"), .string("zoom")]))
        #expect(try document.value("missing", in: Self.table) == nil)
        #expect(throws: TOMLEditError.noTable("nodes.nope")) { try document.value("x", in: "nodes.nope") }

        let settings = try MinecraftSettings(document: document, node: "node-a")
        #expect(settings.whitelist == [MinecraftPlayer(name: "Alpha_1", uuid: "11111111-1111-4111-8111-111111111111")])
        #expect(settings.numbers == [.maxPlayers: 8, .viewDistance: 8, .simulationDistance: 4])
        #expect(settings.difficulty == "normal")
        #expect(settings.mods == ["appleskin_plus", "zoom"])
        #expect(settings.vmEnabled == true)
    }

    /// The lines that differ, by index.
    static func changedLines(_ old: String, _ new: String) -> [Int: String] {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        #expect(a.count == b.count)
        return Dictionary(uniqueKeysWithValues: zip(a, b).enumerated().filter { $0.element.0 != $0.element.1 }.map { ($0.offset, $0.element.1) })
    }

    @Test func changesOnlyTheValueAndKeepsTheCommentColumn() throws {
        var document = TOMLDocument(Self.file)
        try document.set("view_distance", to: .integer(12), in: Self.table)
        #expect(Self.changedLines(Self.file, document.text) == [10: "view_distance = 12             # chunks the server loads"])

        try document.set("difficulty", to: .string("hard"), in: Self.table)
        #expect(try document.value("difficulty", in: Self.table) == .string("hard"))
        #expect(try document.value("max_view_distance", in: Self.table) == .integer(32))
    }

    @Test func rewritesTheWhitelistInPlace() throws {
        var document = TOMLDocument(Self.file)
        let players = [MinecraftPlayer(name: "Alpha_1", uuid: "11111111-1111-4111-8111-111111111111"),
                       MinecraftPlayer(name: "Beta", uuid: "22222222-2222-4222-8222-222222222222")]
        try document.setWhitelist(players, node: "node-a")
        #expect(Self.changedLines(Self.file, document.text) == [14:
            #"whitelist = { "Alpha_1" = "11111111-1111-4111-8111-111111111111", "Beta" = "22222222-2222-4222-8222-222222222222" }  # player name = UUID"#])
        #expect(try MinecraftSettings(document: document, node: "node-a").whitelist == players)

        try document.setWhitelist([], node: "node-a")
        #expect(try document.value("whitelist", in: Self.table) == .table([]))
        #expect(document.text.contains("whitelist = {}  # player name = UUID"))
    }

    @Test func addsAMissingKeyAtTheEndOfItsTable() throws {
        var document = TOMLDocument(Self.file)
        try document.set("max_players", to: .integer(4), in: Self.table + ".vm")
        let lines = document.text.components(separatedBy: "\n")
        #expect(lines[17] == "enable = true")
        #expect(lines[18] == "max_players = 4")
        #expect(lines[19] == "")
        #expect(lines[20] == "[nodes.node-b]")
    }

    @Test func quotesStrings() {
        #expect(TOMLValue.string(#"a "b" \ c"#).rendered == #""a \"b\" \\ c""#)
        #expect(throws: TOMLEditError.self) { try TOMLDocument.parse("1.5") }
    }
}

@Suite struct MinecraftLiveTests {
    static let node = HomelabNode(name: "node-a", statusURL: URL(string: "https://node.invalid/status.json")!)

    @Test func endpointSitsNextToTheStatusFile() {
        #expect(Self.node.minecraftURL.absoluteString == "https://node.invalid/minecraft/")
        let request = try? MinecraftLiveClient(node: Self.node).request("GET", "state")
        #expect(request?.url?.absoluteString == "https://node.invalid/minecraft/state")
    }

    @Test func decodesTheState() throws {
        let state = try MinecraftLiveState.decode(Data("""
        {"running":true,"players":["Alpha_1"],"tps":19.8,"started_at":"2026-12-21T19:00:00Z",
         "idle_stop_at":null,"whitelist":["Alpha_1","Beta"]}
        """.utf8))
        #expect(state.running && state.players == ["Alpha_1"] && state.tps == 19.8)
        #expect(MinecraftLiveState.date(state.startedAt) == Date(timeIntervalSince1970: 1_797_879_600))
        #expect(state.idleStopAt == nil)
        let stopped = try MinecraftLiveState.decode(Data(#"{"running":false,"players":[],"whitelist":[]}"#.utf8))
        #expect(!stopped.running && stopped.tps == nil)
    }

    @Test func writesCarryTheHeaderAndReadsDoNot() async throws {
        let stub = StubTransport { request in
            if request.route("GET", "/code") { return (404, Data()) }
            if request.route("GET", "/state") { return (200, Data(#"{"running":false,"players":[],"whitelist":[]}"#.utf8)) }
            return (200, Data("{}".utf8))
        }
        let client = MinecraftLiveClient(node: Self.node, send: stub.send)
        _ = try await client.state()
        #expect(try await client.code() == nil)
        try await client.start()
        try await client.stop()
        try await client.rotate()
        try await client.addToWhitelist(MinecraftPlayer(name: "Beta", uuid: "22222222-2222-4222-8222-222222222222"))

        for request in stub.requests {
            #expect(request.value(forHTTPHeaderField: "X-Sjel") == (request.httpMethod == "POST" ? "1" : nil))
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
        #expect(stub.writes.map { $0.url!.lastPathComponent } == ["start", "stop", "rotate", "whitelist"])
        #expect(stub.writes.last?.json as? [String: String] == ["name": "Beta", "uuid": "22222222-2222-4222-8222-222222222222"])
    }

    @Test func forbiddenIsNamed() async {
        let stub = StubTransport { _ in (403, Data()) }
        await #expect(throws: MinecraftRequestError.notAllowed) { try await MinecraftLiveClient(node: Self.node, send: stub.send).start() }
        #expect(MinecraftRequestError.notAllowed.errorDescription == "Not allowed from this device or login.")
    }

    @Test func playerNamesAndUUIDs() async throws {
        #expect(MinecraftPlayer.formatUUID("8F53BA910F704BA891669A23B0166001") == "8f53ba91-0f70-4ba8-9166-9a23b0166001")
        #expect(MinecraftPlayer.formatUUID("xyz") == nil)
        #expect(MinecraftPlayer.isValidName("Beta_2") && !MinecraftPlayer.isValidName("no") && !MinecraftPlayer.isValidName("a/b"))

        let stub = StubTransport { request in
            request.url!.lastPathComponent == "beta"
                ? (200, Data(#"{"id":"22222222222242228222222222222222","name":"Beta"}"#.utf8))
                : (404, Data())
        }
        let player = try await MojangLookup.player(named: "beta", send: stub.send)
        #expect(player == MinecraftPlayer(name: "Beta", uuid: "22222222-2222-4222-8222-222222222222"))
        #expect(stub.requests.first?.url?.absoluteString == "https://api.mojang.com/users/profiles/minecraft/beta")
        await #expect(throws: MinecraftRequestError.unknownPlayer("ghost")) { try await MojangLookup.player(named: "ghost", send: stub.send) }
    }
}

@MainActor @Suite struct MinecraftStoreTests {
    nonisolated static let mainCommit = "c0ffee"
    nonisolated static let branchCommit = "beef01"

    /// GitHub, Mojang and the node, as one stub. `running` sets the live state.
    static func stub(running: Bool, checks: String = #"[{"name":"check","status":"completed","conclusion":"success"},{"name":"deploy","status":"completed","conclusion":"skipped"}]"#, file: String = TOMLEditTests.file) -> StubTransport {
        let content = Data(file.utf8).base64EncodedString(options: .lineLength76Characters)
            .replacingOccurrences(of: "\r\n", with: "\n")
        let pull = #"{"number":41,"state":"open","mergeable":true,"html_url":"https://github.com/example/homelab/pull/41","head":{"ref":"sjel/minecraft-1","sha":"\#(branchCommit)"}}"#
        return StubTransport { request in
            let path = request.url!.path()
            switch (request.httpMethod ?? "GET", request.url!.host() ?? "") {
            case ("GET", "api.mojang.com"):
                return (200, Data(#"{"id":"22222222222242228222222222222222","name":"Beta"}"#.utf8))
            case ("GET", "node.invalid"):
                return (200, Data(#"{"running":\#(running),"players":[],"whitelist":["Alpha_1"]}"#.utf8))
            case ("POST", "node.invalid"):
                return (200, Data(#"{"live":true,"persisted":false}"#.utf8))
            case ("GET", "api.github.com") where path.contains("/git/ref/heads/"):
                return (200, Data(#"{"object":{"sha":"\#(path.hasSuffix("/main") ? mainCommit : branchCommit)"}}"#.utf8))
            case ("GET", "api.github.com") where path.hasSuffix("/contents/nodes.toml"):
                return (200, Data(#"{"sha":"blob1","content":"\#(content.replacingOccurrences(of: "\n", with: "\\n"))"}"#.utf8))
            case ("POST", "api.github.com") where path.hasSuffix("/git/refs"):
                return (201, Data(#"{"object":{"sha":"\#(mainCommit)"}}"#.utf8))
            case ("PUT", "api.github.com") where path.hasSuffix("/contents/nodes.toml"):
                return (200, Data(#"{"content":{"sha":"blob2"}}"#.utf8))
            case ("POST", "api.github.com") where path.hasSuffix("/pulls"), ("GET", "api.github.com") where path.hasSuffix("/pulls/41"):
                return (200, Data(pull.utf8))
            case ("GET", "api.github.com") where path.hasSuffix("/actions/runs"):
                guard request.url!.query()?.contains("head_sha=\(branchCommit)") == true else { return (500, Data()) }
                if checks == "forbidden" { return (403, Data()) }
                return (200, Data(#"{"total_count":2,"workflow_runs":\#(checks)}"#.utf8))
            case ("PUT", "api.github.com") where path.hasSuffix("/pulls/41/merge"):
                return (200, Data(#"{"merged":true}"#.utf8))
            default:
                return (500, Data())
            }
        }
    }

    static func store(_ stub: StubTransport, token: String? = "test-token") -> MinecraftStore {
        MinecraftStore(node: MinecraftLiveTests.node, repository: "example/homelab", defaults: HomelabTests.freshDefaults(), send: stub.send, loadToken: { token })
    }

    @Test func openingAndEditingSendsNothing() async {
        let stub = Self.stub(running: true)
        let store = Self.store(stub)
        await store.refresh()
        #expect(store.settingsError == nil)
        #expect(store.settings?.whitelist.map(\.name) == ["Alpha_1"])
        #expect(store.live?.running == true)
        store.set(.maxPlayers, 10)
        store.setDifficulty("hard")
        store.remove(MinecraftPlayer(name: "Alpha_1", uuid: ""))
        #expect(store.changes == ["Whitelist: remove Alpha_1", "max_players: 8 → 10", "difficulty: normal → hard"])
        #expect(stub.writes.isEmpty)
        // The file was read at the commit main pointed to, not at a moving branch name.
        #expect(stub.requests.contains { $0.url!.query()?.contains("ref=\(Self.mainCommit)") == true })
        store.discardChanges()
        #expect(store.changes.isEmpty)
    }

    @Test func addingAPlayerWhileRunningAddsLiveAndOpensAPullRequest() async throws {
        let stub = Self.stub(running: true)
        let store = Self.store(stub)
        await store.refresh()
        await store.add(playerNamed: "beta")
        #expect(store.settingsError == nil)
        #expect(store.pullRequest?.number == 41)

        let writes = stub.writes
        #expect(writes.map { "\($0.httpMethod!) \($0.url!.host()!)\($0.url!.path())" } == [
            "POST node.invalid/minecraft/whitelist",
            "POST api.github.com/repos/example/homelab/git/refs",
            "PUT api.github.com/repos/example/homelab/contents/nodes.toml",
            "POST api.github.com/repos/example/homelab/pulls",
        ])
        #expect(writes[1].json["sha"] as? String == Self.mainCommit)
        let put = writes[2].json
        #expect(put["sha"] as? String == "blob1")
        let text = String(decoding: Data(base64Encoded: put["content"] as! String)!, as: UTF8.self)
        #expect(TOMLEditTests.changedLines(TOMLEditTests.file, text).values.first?.contains(#""Beta" = "22222222-2222-4222-8222-222222222222""#) == true)
        #expect(writes[3].json["base"] as? String == "main")

        // The token goes to GitHub only.
        for request in stub.requests {
            let isGitHub = request.url!.host() == "api.github.com"
            #expect((request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token") == isGitHub)
        }

        await store.refreshPullRequest()
        #expect(store.ci == .passed)
        await store.merge()
        let merge = try #require(stub.writes.last)
        #expect(merge.url!.path().hasSuffix("/pulls/41/merge"))
        #expect(merge.json["sha"] as? String == Self.branchCommit)
    }

    @Test func theGameMayRunBehindTheNodeThatAnswersForIt() async throws {
        let moved = TOMLEditTests.file.replacingOccurrences(of: "nodes.node-a.minecraft", with: "nodes.node-b.minecraft")
        #expect(MinecraftSettings.node(in: TOMLDocument(moved)) == "node-b")
        #expect(MinecraftSettings.node(in: TOMLDocument("[nodes.node-b]\n")) == nil)
        let stub = Self.stub(running: true, file: moved)
        let store = Self.store(stub)
        await store.refresh()
        #expect(store.settings?.whitelist.map(\.name) == ["Alpha_1"])
        store.set(.maxPlayers, 10)
        #expect(store.changes == ["max_players: 8 → 10"])
        await store.add(playerNamed: "beta")
        #expect(store.settingsError == nil)
        #expect(stub.writes.first?.url?.host() == "node.invalid")
    }

    @Test func stoppedServerGetsNoLiveAdd() async {
        let stub = Self.stub(running: false)
        let store = Self.store(stub)
        await store.refresh()
        await store.add(playerNamed: "beta")
        #expect(!stub.writes.contains { $0.url!.host() == "node.invalid" })
        #expect(stub.writes.count == 3)
    }

    @Test func failedOrRunningChecksBlockTheMerge() async {
        for checks in [#"[{"name":"check","status":"completed","conclusion":"failure"}]"#,
                       #"[{"name":"check","status":"in_progress","conclusion":null}]"#, "[]"] {
            let stub = Self.stub(running: false, checks: checks)
            let store = Self.store(stub)
            await store.refresh()
            await store.add(playerNamed: "beta")
            await store.refreshPullRequest()
            #expect(store.ci != .passed)
            await store.merge()
            #expect(!stub.writes.contains { $0.url!.path().hasSuffix("/merge") })
        }
        #expect(CIState(runs: [.init(name: "check", status: "completed", conclusion: "failure")]) == .failed(["check"]))
    }

    @Test func missingActionsAccessIsNamed() async {
        let stub = Self.stub(running: false, checks: "forbidden")
        let store = Self.store(stub)
        await store.refresh()
        await store.add(playerNamed: "beta")
        await store.refreshPullRequest()
        #expect(store.settingsError == MinecraftRequestError.needsActionsRead.errorDescription)
        await store.merge()
        #expect(!stub.writes.contains { $0.url!.path().hasSuffix("/merge") })
    }

    @Test func missingTokenAsksForSetup() async {
        let stub = Self.stub(running: false)
        let store = Self.store(stub, token: nil)
        await store.refresh()
        #expect(!store.hasToken)
        #expect(store.settingsError == nil)
        #expect(!stub.requests.contains { $0.url!.host() == "api.github.com" })
    }

    @Test func tokenLookupIsDeferredUntilSettingsLoad() async {
        let stub = Self.stub(running: false)
        let lookups = LockedCounter()
        let store = MinecraftStore(node: MinecraftLiveTests.node, repository: "example/homelab", defaults: UserDefaults(suiteName: "mc-lazy-\(UUID())")!, send: stub.send) {
            lookups.increment()
            return nil
        }
        #expect(lookups.value == 0)
        #expect(!store.checkedToken)
        await store.loadSettings()
        #expect(lookups.value == 1)
        #expect(store.checkedToken && !store.hasToken)
    }

    @Test func withoutConfigItNamesTheGapAndSendsNothing() async {
        let stub = Self.stub(running: true)
        let store = MinecraftStore(node: nil, repository: nil, defaults: HomelabTests.freshDefaults(), send: stub.send, loadToken: { "test-token" })
        await store.refresh()
        #expect(store.liveError?.contains("node is not configured") == true)
        #expect(store.settingsError?.contains("repository is not configured") == true)
        #expect(stub.requests.isEmpty)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
