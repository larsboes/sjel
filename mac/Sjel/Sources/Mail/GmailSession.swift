import Foundation
import Security

/// The app owns the Google grant. Only a short-lived access token goes to mail-triage.
actor GmailSession {
    static let shared = GmailSession(store: .keychain())
    static let scopes: Set<String> = [
        "openid", "https://www.googleapis.com/auth/userinfo.email",
        "https://www.googleapis.com/auth/gmail.messages.modify",
        "https://www.googleapis.com/auth/gmail.messages.readonly",
        "https://www.googleapis.com/auth/gmail.modify",
    ]

    struct Client: Sendable {
        let id, secret: String
    }

    struct Grant: Codable, Sendable {
        let clientID, subject, email, refreshToken: String
    }

    struct Store: Sendable {
        var client: @Sendable () throws -> Client
        var read: @Sendable () throws -> Data?
        var write: @Sendable (Data?) throws -> Void
    }

    enum Failure: Error, Equatable, LocalizedError {
        case access, client, keychain, offline, permission, wrongAccount, invalid, busy

        var errorDescription: String? {
            switch self {
            case .access: "Sign in to Gmail again."
            case .client: "Check the Google Desktop client and its Keychain entry."
            case .keychain: "Allow Sjel to use Keychain, then try again."
            case .offline: "Google didn’t respond. Check your connection."
            case .permission: "Google didn’t grant the requested Gmail permissions and offline access."
            case .wrongAccount: "Choose the same Google account or remove the saved sign-in first."
            case .invalid: "Couldn’t verify Google’s response. Try again."
            case .busy: "A Gmail sign-in is already in progress."
            }
        }
    }

    private struct Token: Decodable {
        let access_token, token_type: String
        let refresh_token, scope: String?
        let expires_in: Int
    }
    private struct Identity: Decodable {
        let sub, email: String
        let email_verified: Bool
    }
    typealias Authorize = @Sendable (String, Set<String>) async throws -> [String: String]
    typealias Send = @Sendable (URLRequest) async throws -> (Data, Int)
    private let store: Store
    private let authorize: Authorize
    private let send: Send
    private var cached: (value: String, expires: ContinuousClock.Instant)?
    private var connecting = false
    private var refreshing: Task<String, Error>?

    init(store: Store, authorize: @escaping Authorize = { id, scopes in
        try await GoogleDesktopOAuth.authorize(clientID: id, scopes: scopes, returnTo: "Sjel")
    }, send: @escaping Send = googleHTTPS) {
        self.store = store
        self.authorize = authorize
        self.send = send
    }

    private func saved() throws -> Grant? {
        guard let data = try store.read() else { return nil }
        guard let grant = try? JSONDecoder().decode(Grant.self, from: data),
              !grant.refreshToken.isEmpty, !grant.subject.isEmpty, !grant.email.isEmpty else { throw Failure.keychain }
        return grant
    }

    func account() throws -> String? { try saved()?.email }

    func connect() async throws {
        guard !connecting, refreshing == nil else { throw Failure.busy }
        connecting = true
        defer { connecting = false }
        let previous = try saved()
        let client = try store.client()
        try Task.checkCancellation()
        var params = try await authorize(client.id, Self.scopes)
        try Task.checkCancellation()
        params["client_secret"] = client.secret
        let token = try await exchange(params)
        guard let refresh = token.refresh_token, !refresh.isEmpty, token.scope != nil else { throw Failure.permission }
        var request = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        request.setValue("Bearer \(token.access_token)", forHTTPHeaderField: "Authorization")
        let (data, status) = try await requestGoogle(request)
        guard status == 200, let identity = try? JSONDecoder().decode(Identity.self, from: data),
              identity.email_verified, !identity.sub.isEmpty, !identity.email.isEmpty else { throw Failure.invalid }
        if let previous, previous.subject != identity.sub { throw Failure.wrongAccount }
        try Task.checkCancellation()
        try persist(Grant(clientID: client.id, subject: identity.sub, email: identity.email, refreshToken: refresh))
        cache(token)
    }

    func disconnect() throws {
        guard !connecting, refreshing == nil else { throw Failure.busy }
        try store.write(nil)
        cached = nil
    }

    func accessToken() async throws -> String {
        guard !connecting else { throw Failure.busy }
        if let cached, cached.expires > .now { return cached.value }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await refresh() }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    func invalidate(_ value: String) {
        if cached?.value == value { cached = nil }
    }

    private func refresh() async throws -> String {
        guard let grant = try saved() else { throw Failure.access }
        let client = try store.client()
        guard client.id == grant.clientID else { throw Failure.client }
        let token = try await exchange(["client_id": client.id, "client_secret": client.secret,
                                        "grant_type": "refresh_token", "refresh_token": grant.refreshToken])
        if let next = token.refresh_token, !next.isEmpty, next != grant.refreshToken {
            try persist(Grant(clientID: client.id, subject: grant.subject, email: grant.email, refreshToken: next))
        }
        cache(token)
        return token.access_token
    }

    private func cache(_ token: Token) {
        cached = (token.access_token, .now + .seconds(min(3600, token.expires_in) - 60))
    }

    private func persist(_ grant: Grant) throws {
        try store.write(JSONEncoder().encode(grant))
    }

    private func requestGoogle(_ request: URLRequest) async throws -> (Data, Int) {
        do { return try await send(request) }
        catch {
            try Task.checkCancellation()
            throw Failure.offline
        }
    }

    private func exchange(_ params: [String: String]) async throws -> Token {
        let (data, status) = try await requestGoogle(GoogleDesktopOAuth.form("token", params))
        guard status == 200 else {
            struct Problem: Decodable { let error: String }
            switch (try? JSONDecoder().decode(Problem.self, from: data))?.error {
            case "invalid_grant": throw Failure.access
            case "invalid_client", "unauthorized_client": throw Failure.client
            default: throw status >= 500 ? Failure.offline : Failure.invalid
            }
        }
        guard let token = try? JSONDecoder().decode(Token.self, from: data),
              token.token_type.lowercased() == "bearer", token.expires_in > 0,
              !token.access_token.isEmpty, token.access_token.utf8.count <= 8192,
              token.access_token.wholeMatch(of: #/[a-zA-Z0-9._~+\/\-]+=*/#) != nil else { throw Failure.invalid }
        if let scope = token.scope {
            let granted = Set(scope.split(separator: " ").map { $0 == "email" ? "https://www.googleapis.com/auth/userinfo.email" : String($0) })
            guard granted == Self.scopes else { throw Failure.permission }
        }
        return token
    }
}

extension GmailSession.Store {
    /// Only the signed app uses the real store. A test vault must never prompt for credentials.
    static func keychain() -> Self {
        let grant = KeychainItem(service: "io.github.larsboes.sjel.mac.gmail", account: "authorization")
        return Self(client: {
            struct Configuration: Decodable { let clientID, service, account: String }
            let url = URL.homeDirectory.appending(path: ".config/sjel/gmail-client.json")
            guard let data = try? Data(contentsOf: url),
                  let config = try? JSONDecoder().decode(Configuration.self, from: data),
                  GoogleDesktopOAuth.isClientID(config.clientID),
                  !config.service.isEmpty, !config.account.isEmpty else { throw GmailSession.Failure.client }
            let item = KeychainItem(service: config.service, account: config.account)
            guard let bytes = try item.read() else { throw GmailSession.Failure.client }
            return try GmailSession.Client(id: config.clientID, secret: decodeSecret(bytes))
        }, read: { try grant.read() }, write: { try grant.write($0) })
    }

    static func decodeSecret(_ bytes: Data) throws -> String {
        let value = String(decoding: bytes, as: UTF8.self)
        let prefix = "go-keyring-base64:"
        let raw = value.hasPrefix(prefix) ? Data(base64Encoded: String(value.dropFirst(prefix.count))) : bytes
        guard let raw, let secret = String(data: raw, encoding: .utf8),
              secret.range(of: #"^GOCSPX-[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil else {
            throw GmailSession.Failure.client
        }
        return secret
    }

    private struct KeychainItem: Sendable {
        let service, account: String
        private func query() throws -> [String: Any] {
            guard ProcessInfo.processInfo.environment["SJEL_VAULT"]?.isEmpty != false else {
                throw GmailSession.Failure.keychain
            }
            return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                    kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false]
        }

        func read() throws -> Data? {
            var match = try query()
            match[kSecReturnData as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(match as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let value = result as? Data else { throw GmailSession.Failure.keychain }
            return value
        }

        func write(_ value: Data?) throws {
            let key = try query()
            if let value {
                let attributes = [kSecValueData as String: value]
                var status = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
                if status == errSecItemNotFound {
                    status = SecItemAdd(key.merging(attributes) { _, rhs in rhs } as CFDictionary, nil)
                }
                guard status == errSecSuccess else { throw GmailSession.Failure.keychain }
            } else {
                let status = SecItemDelete(key as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else { throw GmailSession.Failure.keychain }
            }
        }
    }
}
