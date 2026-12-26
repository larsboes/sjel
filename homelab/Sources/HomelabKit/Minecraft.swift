import Foundation
import Observation
import Security

/// Sends one request and returns the answer with its HTTP status. Tests pass a stub.
public typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

public enum HomelabHTTP {
    /// The network, or `HomelabFixture` in an app test.
    public static let session: HTTPTransport = { request in
        if HomelabFixture.isActive { return try await HomelabFixture.transport(request) }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// A request that got an answer other than success.
public enum MinecraftRequestError: Error, Equatable, LocalizedError {
    /// 403 from the node: Tailscale identity is not the owner's.
    case notAllowed
    case status(Int, String)
    case invalidName
    case unknownPlayer(String)
    /// 403 on the Actions runs: the GitHub token lacks Actions read access.
    case needsActionsRead
    /// `HomelabConfig` lacks this value.
    case notConfigured(String)

    public var errorDescription: String? {
        switch self {
        case .notAllowed: "Not allowed from this device or login."
        case .status(let code, let what): "\(what) answered HTTP \(code)."
        case .invalidName: "A Minecraft name has 3 to 16 letters, digits or underscores."
        case .unknownPlayer(let name): "Mojang knows no player named \(name)."
        case .needsActionsRead: "The GitHub token needs Actions: Read-only to show the checks."
        case .notConfigured(let what): "\(what) is not configured. \(HomelabConfig.setupHint)"
        }
    }
}

// MARK: - Settings in nodes.toml

public struct MinecraftPlayer: Hashable, Sendable, Identifiable {
    public var name: String
    public var uuid: String
    public var id: String { name.lowercased() }

    public init(name: String, uuid: String) {
        self.name = name
        self.uuid = uuid
    }

    /// Mojang's name rule.
    public static func isValidName(_ name: String) -> Bool {
        name.wholeMatch(of: /[A-Za-z0-9_]{3,16}/) != nil
    }

    /// `8f53ba910f70…` as `8f53ba91-0f70-4ba8-9166-9a23b0166001`. Nil unless 32 hex digits.
    public static func formatUUID(_ raw: String) -> String? {
        let hex = raw.replacingOccurrences(of: "-", with: "").lowercased()
        guard hex.count == 32, hex.allSatisfy(\.isHexDigit) else { return nil }
        var parts: [Substring] = []
        var rest = Substring(hex)
        for length in [8, 4, 4, 4, 12] {
            parts.append(rest.prefix(length))
            rest = rest.dropFirst(length)
        }
        return parts.joined(separator: "-")
    }
}

/// The values HomelabKit shows from `[nodes.<node>.minecraft]`. The homelab repository's
/// `modules/minecraft.nix` owns their meaning.
public struct MinecraftSettings: Equatable, Sendable {
    public enum Key: String, CaseIterable, Sendable {
        case maxPlayers = "max_players"
        case viewDistance = "view_distance"
        case simulationDistance = "simulation_distance"

        public var title: String {
            switch self {
            case .maxPlayers: "Max players"
            case .viewDistance: "View distance"
            case .simulationDistance: "Simulation distance"
            }
        }

        /// The range the editor offers.
        public var range: ClosedRange<Int> {
            switch self {
            case .maxPlayers: 1...20
            case .viewDistance: 2...32
            case .simulationDistance: 2...16
            }
        }
    }

    public static let difficulties = ["peaceful", "easy", "normal", "hard"]

    public var whitelist: [MinecraftPlayer]
    public var numbers: [Key: Int]
    public var difficulty: String?
    public var mods: [String]
    public var vmEnabled: Bool?

    public init(document: TOMLDocument, node: String) throws {
        let table = Self.table(node)
        whitelist = try document.value("whitelist", in: table)?.table?.compactMap { entry in
            entry.value.string.map { MinecraftPlayer(name: entry.key, uuid: $0) }
        } ?? []
        var numbers: [Key: Int] = [:]
        for key in Key.allCases {
            numbers[key] = try document.value(key.rawValue, in: table)?.integer
        }
        self.numbers = numbers
        difficulty = try document.value("difficulty", in: table)?.string
        mods = try document.value("horizon_mods", in: table)?.array?.compactMap(\.string) ?? []
        vmEnabled = try? document.value("enable", in: table + ".vm")?.bool
    }

    public static func table(_ node: String) -> String { "nodes.\(node).minecraft" }

    /// The node that hosts the game. The node that answers for it can be another one, its gateway.
    public static func node(in document: TOMLDocument) -> String? {
        document.tables.lazy.compactMap { $0.wholeMatch(of: /nodes\.([A-Za-z0-9_-]+)\.minecraft/).map { String($0.1) } }.first
    }

    /// One line per difference, for the pull request.
    public func changes(from base: MinecraftSettings) -> [String] {
        var lines: [String] = []
        let oldNames = Set(base.whitelist.map(\.id)), newNames = Set(whitelist.map(\.id))
        lines += whitelist.filter { !oldNames.contains($0.id) }.map { "Whitelist: add \($0.name)" }
        lines += base.whitelist.filter { !newNames.contains($0.id) }.map { "Whitelist: remove \($0.name)" }
        for key in Key.allCases where numbers[key] != base.numbers[key] {
            lines.append("\(key.rawValue): \(base.numbers[key].map(String.init) ?? "unset") → \(numbers[key].map(String.init) ?? "unset")")
        }
        if difficulty != base.difficulty {
            lines.append("difficulty: \(base.difficulty ?? "unset") → \(difficulty ?? "unset")")
        }
        return lines
    }
}

extension TOMLDocument {
    mutating func setWhitelist(_ players: [MinecraftPlayer], node: String) throws {
        try set("whitelist", to: .table(players.map { .init($0.name, .string($0.uuid)) }), in: MinecraftSettings.table(node))
    }
}

// MARK: - GitHub

/// The fine-grained token Sjel uses for the homelab repository. It is read from the keychain and
/// sent only to api.github.com.
public enum GitHubToken {
    public static let service = "io.github.larsboes.sjel.github"
    public static let account = "homelab"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public static func load() -> String? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true]) { _, new in new } as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { return nil }
        return token
    }

    /// Stores a token the owner pasted. HomelabKit never creates one.
    public static func save(_ token: String) throws {
        let data = Data(token.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        var attributes: [String: Any] = [kSecValueData as String: data]
        #if os(iOS)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw MinecraftRequestError.status(Int(status), "Keychain") }
    }

    /// The Mac command. `-w` last makes `security` ask for the token, so it stays out of the shell history.
    public static let setupCommand = "security add-generic-password -U -s \(service) -a \(account) -w"
}

public struct PullRequest: Decodable, Equatable, Sendable {
    public struct Head: Decodable, Equatable, Sendable {
        public var ref: String
        public var sha: String
    }

    public var number: Int
    public var state: String
    public var merged: Bool?
    public var mergeable: Bool?
    public var htmlUrl: URL
    public var head: Head

    public var isOpen: Bool { state == "open" }
}

/// The GitHub Actions runs on a pull request's head commit. The homelab CI is Actions on
/// self-hosted runners, so commit statuses stay empty.
public enum CIState: Equatable, Sendable {
    case pending(Int)
    case passed
    case failed([String])

    static let fine: Set<String> = ["success", "skipped", "neutral"]

    init(runs: [WorkflowRun]) {
        let failed = runs.filter { $0.status == "completed" && !Self.fine.contains($0.conclusion ?? "") }
        let open = runs.filter { $0.status != "completed" }
        if !failed.isEmpty { self = .failed(failed.map(\.name)) }
        else if runs.isEmpty || !open.isEmpty { self = .pending(open.count) }
        else { self = .passed }
    }

    struct WorkflowRun: Decodable {
        var name: String
        var status: String
        var conclusion: String?
    }
}

/// The calls HomelabKit makes to the homelab repository. Each one is an owner action or a read.
public struct GitHubClient: Sendable {
    public static let path = "nodes.toml"
    public static let base = "main"

    let token: String
    let send: HTTPTransport
    let api: URL

    /// `repository` is `owner/name`.
    public init(repository: String, token: String, send: @escaping HTTPTransport = HomelabHTTP.session) {
        api = URL(string: "https://api.github.com/repos/")!.appending(path: repository, directoryHint: .isDirectory)
        self.token = token
        self.send = send
    }

    struct File: Decodable { var sha: String; var content: String }
    struct Ref: Decodable { struct Object: Decodable { var sha: String }; var object: Object }
    struct Commit: Decodable { struct Inner: Decodable { var sha: String }; var commit: Inner }
    struct Runs: Decodable { var workflowRuns: [CIState.WorkflowRun] }

    func request(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) throws -> URLRequest {
        var url = api.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    func call<T: Decodable>(_ type: T.Type, _ method: String, _ path: String,
                            query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> T {
        let (data, response) = try await send(try request(method, path, query: query, body: body))
        guard (200..<300).contains(response.statusCode) else { throw MinecraftRequestError.status(response.statusCode, "GitHub") }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    /// The commit `branch` points to.
    public func head(_ branch: String) async throws -> String {
        try await call(Ref.self, "GET", "git/ref/heads/\(branch)").object.sha
    }

    /// `nodes.toml` at a commit or branch, with the blob SHA a later write needs.
    public func file(at ref: String) async throws -> (text: String, sha: String) {
        let file = try await call(File.self, "GET", "contents/\(Self.path)", query: [URLQueryItem(name: "ref", value: ref)])
        guard let data = Data(base64Encoded: file.content, options: .ignoreUnknownCharacters),
              let text = String(data: data, encoding: .utf8) else { throw MinecraftRequestError.status(200, "GitHub (file not UTF-8)") }
        return (text, file.sha)
    }

    public func createBranch(_ name: String, at sha: String) async throws {
        _ = try await call(Ref.self, "POST", "git/refs", body: ["ref": "refs/heads/\(name)", "sha": sha])
    }

    /// Commits the new file to `branch` and returns the new file's blob SHA.
    public func commit(_ text: String, replacing sha: String, on branch: String, message: String) async throws -> String {
        struct Answer: Decodable { struct Blob: Decodable { var sha: String }; var content: Blob }
        let answer = try await call(Answer.self, "PUT", "contents/\(Self.path)", body: [
            "message": message, "content": Data(text.utf8).base64EncodedString(), "sha": sha, "branch": branch,
        ])
        return answer.content.sha
    }

    public func openPullRequest(title: String, body: String, head: String) async throws -> PullRequest {
        try await call(PullRequest.self, "POST", "pulls", body: ["title": title, "body": body, "head": head, "base": Self.base])
    }

    public func pullRequest(_ number: Int) async throws -> PullRequest {
        try await call(PullRequest.self, "GET", "pulls/\(number)")
    }

    public func checks(_ sha: String) async throws -> CIState {
        do {
            let runs = try await call(Runs.self, "GET", "actions/runs", query: [URLQueryItem(name: "head_sha", value: sha)])
            return CIState(runs: runs.workflowRuns)
        } catch MinecraftRequestError.status(403, _) {
            throw MinecraftRequestError.needsActionsRead
        }
    }

    /// Merges only if the head is still `sha`, so a commit pushed after the checks is not merged unseen.
    public func merge(_ number: Int, sha: String) async throws {
        struct Answer: Decodable { var merged: Bool }
        _ = try await call(Answer.self, "PUT", "pulls/\(number)/merge", body: ["sha": sha, "merge_method": "merge"])
    }
}

// MARK: - Mojang

public enum MojangLookup {
    static let base = URL(string: "https://api.mojang.com/users/profiles/minecraft/")!

    /// The player's name as Mojang spells it, and the UUID in 8-4-4-4-12 form.
    public static func player(named name: String, send: @escaping HTTPTransport = HomelabHTTP.session) async throws -> MinecraftPlayer {
        guard MinecraftPlayer.isValidName(name) else { throw MinecraftRequestError.invalidName }
        let (data, response) = try await send(URLRequest(url: base.appending(path: name), timeoutInterval: 10))
        if response.statusCode == 404 || response.statusCode == 204 { throw MinecraftRequestError.unknownPlayer(name) }
        guard response.statusCode == 200 else { throw MinecraftRequestError.status(response.statusCode, "Mojang") }
        struct Profile: Decodable { var id: String; var name: String }
        let profile = try JSONDecoder().decode(Profile.self, from: data)
        guard let uuid = MinecraftPlayer.formatUUID(profile.id) else { throw MinecraftRequestError.status(200, "Mojang (no UUID)") }
        return MinecraftPlayer(name: profile.name, uuid: uuid)
    }
}

// MARK: - Live control on the node

/// The node's `GET minecraft/state`, served by the homelab repository's Minecraft live endpoint.
public struct MinecraftLiveState: Decodable, Equatable, Sendable {
    public var running: Bool
    public var players: [String]
    public var tps: Double?
    public var startedAt: String?
    public var idleStopAt: String?
    public var whitelist: [String]

    public static func decode(_ data: Data) throws -> Self {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Self.self, from: data)
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text))
            ?? (try? Date.ISO8601FormatStyle().parse(text))
    }
}

extension HomelabNode {
    /// The live control endpoint, next to `status.json` behind the same Tailscale Serve host.
    public var minecraftURL: URL { statusURL.deletingLastPathComponent().appending(path: "minecraft/") }
}

/// Fixed verbs on the node. Tailscale Serve sends the caller's identity; HomelabKit sends no credential.
public struct MinecraftLiveClient: Sendable {
    /// Every write carries it, so a plain browser form cannot start or stop the server.
    public static let writeHeader = ("X-Sjel", "1")

    let base: URL
    let send: HTTPTransport

    public init(node: HomelabNode, send: @escaping HTTPTransport = HomelabHTTP.session) {
        base = node.minecraftURL
        self.send = send
    }

    func request(_ method: String, _ verb: String, body: [String: String]? = nil) throws -> URLRequest {
        var request = URLRequest(url: base.appending(path: verb), timeoutInterval: 15)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if method == "POST" { request.setValue(Self.writeHeader.1, forHTTPHeaderField: Self.writeHeader.0) }
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    func call(_ method: String, _ verb: String, body: [String: String]? = nil) async throws -> (Data, Int) {
        let (data, response) = try await send(try request(method, verb, body: body))
        if response.statusCode == 403 { throw MinecraftRequestError.notAllowed }
        return (data, response.statusCode)
    }

    func ok(_ answer: (Data, Int)) throws -> Data {
        guard (200..<300).contains(answer.1) else { throw MinecraftRequestError.status(answer.1, "The node") }
        return answer.0
    }

    public func state() async throws -> MinecraftLiveState {
        try MinecraftLiveState.decode(try ok(await call("GET", "state")))
    }

    public func start() async throws { _ = try ok(await call("POST", "start")) }
    public func stop() async throws { _ = try ok(await call("POST", "stop")) }
    /// Replaces the invite code. Open tunnels drop, so players reconnect with the new code.
    public func rotate() async throws { _ = try ok(await call("POST", "rotate")) }

    /// The invite code, or nil when the server is not running (404). The caller must not store it.
    public func code() async throws -> String? {
        let answer = try await call("GET", "code")
        if answer.1 == 404 { return nil }
        struct Code: Decodable { var code: String }
        return try JSONDecoder().decode(Code.self, from: try ok(answer)).code
    }

    /// Adds the player to the running server only. `nodes.toml` keeps the lasting list.
    public func addToWhitelist(_ player: MinecraftPlayer) async throws {
        _ = try ok(await call("POST", "whitelist", body: ["name": player.name, "uuid": player.uuid]))
    }
}

// MARK: - Store

/// The Minecraft page. It reads when the page opens. Every write is an owner tap: a pull request
/// for settings, or a live verb on the node.
@MainActor @Observable
public final class MinecraftStore {
    public static let shared = HomelabFixture.isActive
        ? MinecraftStore(defaults: HomelabFixture.defaults, loadToken: { nil })
        : MinecraftStore()

    /// The open pull request's number, so its checks show again after a relaunch.
    static let pullRequestKey = "homelab.minecraft.pullRequest"

    /// Nil when `HomelabConfig` does not name them.
    public let node: HomelabNode?
    public let repository: String?
    public private(set) var hasToken = false
    public private(set) var checkedToken = false
    public private(set) var base: TOMLDocument?
    public private(set) var draft: TOMLDocument?
    public private(set) var pullRequest: PullRequest?
    public private(set) var ci: CIState?
    public private(set) var live: MinecraftLiveState?
    public private(set) var liveError: String?
    public private(set) var settingsError: String?
    public private(set) var busy = false
    /// The branch commit the draft is based on, and the file's blob SHA there.
    private var parent: (ref: String, commit: String, blob: String)?

    private let defaults: UserDefaults
    private let send: HTTPTransport
    private let loadToken: @Sendable () -> String?

    public init(node: HomelabNode? = HomelabConfig.current.node,
                repository: String? = HomelabConfig.current.repository,
                defaults: UserDefaults = .standard,
                send: @escaping HTTPTransport = HomelabHTTP.session,
                loadToken: @escaping @Sendable () -> String? = GitHubToken.load) {
        self.node = node
        self.repository = repository
        self.defaults = defaults
        self.send = send
        self.loadToken = loadToken
    }

    public var settings: MinecraftSettings? { draft.flatMap { try? MinecraftSettings(document: $0, node: host) } }

    private var host: String { base.flatMap(MinecraftSettings.node(in:)) ?? node?.name ?? "" }

    public var changes: [String] {
        guard let draft, let base,
              let new = try? MinecraftSettings(document: draft, node: host),
              let old = try? MinecraftSettings(document: base, node: host) else { return [] }
        return new.changes(from: old)
    }

    func liveClient() throws -> MinecraftLiveClient {
        guard let node else { throw MinecraftRequestError.notConfigured("The homelab node") }
        return MinecraftLiveClient(node: node, send: send)
    }

    private func gitHubClient(token: String) throws -> GitHubClient {
        guard let repository else { throw MinecraftRequestError.notConfigured("The homelab repository") }
        return GitHubClient(repository: repository, token: token, send: send)
    }

    func gitHubClient() throws -> GitHubClient {
        checkedToken = true
        guard let token = loadToken() else { hasToken = false; throw MinecraftRequestError.status(401, "GitHub (no token)") }
        hasToken = true
        return try gitHubClient(token: token)
    }

    private func run(_ work: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await work()
            settingsError = nil
        } catch {
            settingsError = Self.describe(error)
        }
    }

    static func describe(_ error: Error) -> String {
        if let error = error as? URLError { return HomelabStore.describe(error) }
        return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: Reads

    public func refresh() async {
        async let state: Void = refreshLive()
        await loadSettings()
        await state
    }

    public func refreshLive() async {
        do {
            live = try await liveClient().state()
            liveError = nil
        } catch {
            live = nil
            liveError = Self.describe(error)
        }
    }

    /// Reads `nodes.toml` from the open pull request's branch, else from `main`. Drops unsent edits.
    public func loadSettings() async {
        let token = loadToken()
        checkedToken = true
        hasToken = token != nil
        guard let token else { return }
        await run {
            let github = try gitHubClient(token: token)
            var ref = GitHubClient.base
            pullRequest = nil
            ci = nil
            let number = defaults.integer(forKey: Self.pullRequestKey)
            if number > 0 {
                let pull = try await github.pullRequest(number)
                if pull.isOpen {
                    pullRequest = pull
                    ref = pull.head.ref
                    // A token without Actions access still loads the settings. Refresh names the gap.
                    ci = try? await github.checks(pull.head.sha)
                } else {
                    defaults.removeObject(forKey: Self.pullRequestKey)
                }
            }
            let commit = try await github.head(ref)
            let file = try await github.file(at: commit)
            parent = (ref, commit, file.sha)
            base = TOMLDocument(file.text)
            draft = base
        }
    }

    public func refreshPullRequest() async {
        guard let number = pullRequest?.number else { return }
        await run {
            let github = try gitHubClient()
            let pull = try await github.pullRequest(number)
            pullRequest = pull
            if pull.isOpen {
                ci = try await github.checks(pull.head.sha)
            } else {
                ci = nil
                defaults.removeObject(forKey: Self.pullRequestKey)
            }
        }
    }

    // MARK: Draft edits (local until sent)

    public func remove(_ player: MinecraftPlayer) {
        guard let players = settings?.whitelist else { return }
        edit { try $0.setWhitelist(players.filter { $0.id != player.id }, node: host) }
    }

    public func set(_ key: MinecraftSettings.Key, _ value: Int) {
        edit { try $0.set(key.rawValue, to: .integer(value), in: MinecraftSettings.table(host)) }
    }

    public func setDifficulty(_ value: String) {
        edit { try $0.set("difficulty", to: .string(value), in: MinecraftSettings.table(host)) }
    }

    public func discardChanges() { draft = base }

    private func edit(_ change: (inout TOMLDocument) throws -> Void) {
        guard var document = draft else { return }
        do {
            try change(&document)
            draft = document
        } catch {
            settingsError = Self.describe(error)
        }
    }

    // MARK: Owner actions (writes)

    /// Looks up the UUID, adds the player to the running server, and sends the draft as a pull request.
    public func add(playerNamed name: String) async {
        await run {
            let player = try await MojangLookup.player(named: name.trimmingCharacters(in: .whitespaces), send: send)
            guard let current = settings?.whitelist else { return }
            if !current.contains(where: { $0.id == player.id }) {
                guard var document = draft else { return }
                try document.setWhitelist(current + [player], node: MinecraftSettings.node(in: document) ?? host)
                draft = document
            }
            if live?.running == true {
                do {
                    try await liveClient().addToWhitelist(player)
                } catch {
                    liveError = "Live add failed: \(Self.describe(error))"
                }
            }
            try await sendDraft()
        }
    }

    /// Commits the draft to a new branch and opens a pull request, or adds a commit to the open one.
    public func submit() async {
        await run { try await sendDraft() }
    }

    private func sendDraft() async throws {
        let changes = self.changes
        guard !changes.isEmpty, let draft, let parent else { return }
        let github = try gitHubClient()
        let message = "Minecraft: " + changes.joined(separator: "; ")
        if let open = pullRequest, open.isOpen, open.head.ref == parent.ref {
            let blob = try await github.commit(draft.text, replacing: parent.blob, on: parent.ref, message: message)
            self.parent = (parent.ref, try await github.head(parent.ref), blob)
            pullRequest = try await github.pullRequest(open.number)
        } else {
            let branch = "sjel/minecraft-\(Int(Date.now.timeIntervalSince1970))"
            try await github.createBranch(branch, at: parent.commit)
            let blob = try await github.commit(draft.text, replacing: parent.blob, on: branch, message: message)
            let body = changes.map { "- \($0)" }.joined(separator: "\n") + "\n\nOpened from Sjel → Homelab → Minecraft."
            let pull = try await github.openPullRequest(title: String(message.prefix(120)), body: body, head: branch)
            defaults.set(pull.number, forKey: Self.pullRequestKey)
            pullRequest = pull
            self.parent = (branch, pull.head.sha, blob)
        }
        base = draft
        ci = .pending(0)
    }

    /// Merges the open pull request when its checks passed. The auto-deploy applies it on the node.
    public func merge() async {
        guard let pull = pullRequest, ci == .passed else { return }
        await run {
            try await gitHubClient().merge(pull.number, sha: pull.head.sha)
            defaults.removeObject(forKey: Self.pullRequestKey)
        }
        if settingsError == nil { await loadSettings() }
    }

    public func start() async { await liveAction { try await $0.start() } }
    public func stop() async { await liveAction { try await $0.stop() } }
    public func rotate() async { await liveAction { try await $0.rotate() } }

    /// The invite code for the caller to show. The store keeps no copy.
    public func inviteCode() async -> String? {
        do {
            liveError = nil
            guard let code = try await liveClient().code() else {
                liveError = "No invite code: the server is not running."
                return nil
            }
            return code
        } catch {
            liveError = Self.describe(error)
            return nil
        }
    }

    private func liveAction(_ action: (MinecraftLiveClient) async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await action(liveClient())
            await refreshLive()
        } catch {
            liveError = Self.describe(error)
        }
    }
}
