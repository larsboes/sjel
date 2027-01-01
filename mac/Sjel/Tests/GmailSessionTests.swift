import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import Sjel

@Suite("Persistent Gmail sign-in")
struct GmailSessionTests {
    /// Each launch has its own access token. Only the fake Keychain survives.
    final class Fixture: Sendable {
        let saved = Mutex<Data?>(nil)
        let calls = Mutex<[String]>([])
        let client = GmailSession.Client(id: "example.apps.googleusercontent.com", secret: "test-client")
        let identity = Mutex("one")
        let problem = Mutex<String?>(nil)

        func session() -> GmailSession {
            GmailSession(store: .init(client: { self.client }, read: { self.saved.withLock { $0 } },
                                       write: { data in self.saved.withLock { $0 = data } }),
                         authorize: { id, scopes in
                #expect(id == self.client.id)
                #expect(scopes == Set(["openid", "https://www.googleapis.com/auth/userinfo.email",
                                       "https://www.googleapis.com/auth/gmail.messages.modify",
                                       "https://www.googleapis.com/auth/gmail.messages.readonly",
                                       "https://www.googleapis.com/auth/gmail.modify"]))
                return ["client_id": id, "code": "test-code", "grant_type": "authorization_code"]
            }, send: { request in
                guard let url = request.url else { throw GmailSession.Failure.invalid }
                if url.host == "openidconnect.googleapis.com" {
                    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer initial")
                    self.calls.withLock { $0.append("identity") }
                    let sub = self.identity.withLock { $0 }
                    return (Data(#"{"sub":"\#(sub)","email":"a@example.org","email_verified":true}"#.utf8), 200)
                }
                #expect(url.absoluteString == "https://oauth2.googleapis.com/token")
                #expect(request.httpMethod == "POST")
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                #expect(body.contains("client_secret=test-client"))
                let refresh = body.contains("grant_type=refresh_token")
                self.calls.withLock { $0.append(refresh ? "refresh" : "consent") }
                if let problem = self.problem.withLock({ $0 }) {
                    if problem == "network" { throw URLError(.notConnectedToInternet) }
                    if problem == "scope" {
                        return (Data(#"{"token_type":"Bearer","access_token":"new","expires_in":3600,"scope":"openid","refresh_token":"no"}"#.utf8), 200)
                    }
                    return (Data(#"{"error":"invalid_grant","error_description":"private"}"#.utf8), 400)
                }
                if refresh {
                    #expect(body.contains("refresh_token=renew"))
                    return (Data(#"{"token_type":"Bearer","access_token":"fresh","expires_in":3600,"refresh_token":"rotated"}"#.utf8), 200)
                }
                #expect(body.contains("grant_type=authorization_code"))
                let scopes = GmailSession.scopes.sorted().joined(separator: " ")
                return (Data(#"{"token_type":"Bearer","access_token":"initial","expires_in":3600,"scope":"\#(scopes)","refresh_token":"renew"}"#.utf8), 200)
            })
        }
    }

    @MainActor @Test("Google approval checks one ID. A new app instance refreshes silently and saves a rotated grant.")
    func relaunch() async throws {
        let fixture = Fixture()
        let first = fixture.session()
        let tool = MailTool.authorized(session: first) { args, input in
            #expect(args == ["connection", "--check"])
            #expect(input == Data("initial".utf8))
            return .success(Data(#"{"state":"connected","account":null}"#.utf8))
        }
        let settings = ConnectionSettings(tool: tool, server: nil, session: first)
        await settings.readAccount(check: false)
        #expect(settings.gmail == .access)
        #expect(fixture.calls.withLock { $0.isEmpty })
        await settings.reconnect()
        #expect(settings.gmail == .connected && settings.account == "a@example.org")
        await settings.readAccount(check: false)
        #expect(settings.gmail == .connected)
        let stored = try #require(fixture.saved.withLock { $0 })
        let json = String(decoding: stored, as: UTF8.self)
        #expect(!json.contains("initial") && !json.contains("test-client"))
        let second = fixture.session()
        #expect(try await second.account() == "a@example.org")
        async let a = second.accessToken()
        async let b = second.accessToken()
        let tokens = try await [a, b]
        #expect(tokens == ["fresh", "fresh"])
        #expect(fixture.calls.withLock { $0 } == ["consent", "identity", "refresh"])
        let latest = try #require(fixture.saved.withLock { $0 })
        #expect(try JSONDecoder().decode(GmailSession.Grant.self, from: latest).refreshToken == "rotated")
        try await second.disconnect()
        #expect(try await fixture.session().account() == nil)
        await #expect(throws: GmailSession.Failure.access) { try await second.accessToken() }
    }

    @Test("Wrong account, incomplete consent, network loss and revoked grants preserve the last good sign-in")
    func keepGrant() async throws {
        let fixture = Fixture()
        let first = fixture.session()
        try await first.connect()
        let before = try #require(fixture.saved.withLock { $0 })
        fixture.identity.withLock { $0 = "someone-else" }
        await #expect(throws: GmailSession.Failure.wrongAccount) { try await first.connect() }
        fixture.problem.withLock { $0 = "scope" }
        await #expect(throws: GmailSession.Failure.permission) { try await first.connect() }
        let reopened = fixture.session()
        fixture.problem.withLock { $0 = "network" }
        await #expect(throws: GmailSession.Failure.offline) { try await reopened.accessToken() }
        fixture.problem.withLock { $0 = "expired" }
        await #expect(throws: GmailSession.Failure.access) { try await reopened.accessToken() }
        #expect(fixture.saved.withLock { $0 } == before)
    }

    @Test("An access failure invalidates the cache and never repeats a write")
    func writeOnce() async throws {
        let fixture = Fixture()
        let session = fixture.session()
        try await session.connect()
        let count = Mutex(0)
        let tool = MailTool.authorized(session: session) { args, input in
            count.withLock { $0 += 1 }
            #expect(args.first == "apply" && input == Data("initial".utf8))
            return .failure(.access("Denied"))
        }
        _ = await tool.run(["apply", "archive"])
        #expect(count.withLock { $0 } == 1)
        #expect(try await session.accessToken() == "fresh")
    }

    @Test("Partial failures preserve the receipt and force a fresh token for the next operation")
    func partial() async throws {
        let fixture = Fixture()
        let session = fixture.session()
        try await session.connect()
        let tool = MailTool.authorized(session: session) { _, _ in
            .success(Data(#"{"changed":["one"],"error":"Check access"}"#.utf8))
        }
        let receipt = try await tool.move(.archive, thread: "thread", messages: ["one", "two"])
        #expect(receipt.changed == ["one"] && receipt.error != nil)
        #expect(try await session.accessToken() == "fresh")
    }

    @Test("Cancel during sign-in leaves no saved authorization")
    func cancel() async throws {
        let session = GmailSession(store: .init(client: { Fixture().client }, read: { nil },
                                                write: { _ in Issue.record("Unexpected write") }),
                                   authorize: { _, _ in try await Task.sleep(for: .seconds(10)); return [:] })
        let task = Task { try await session.connect() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try await session.account() == nil)
    }

    @Test("Keychain client formats are checked without logging the value")
    func clientFormat() throws {
        let value = "GOCSPX-test"
        let encoded = "go-keyring-base64:" + Data(value.utf8).base64EncodedString()
        for input in [value, encoded] {
            #expect(try GmailSession.Store.decodeSecret(Data(input.utf8)) == value)
        }
        #expect(throws: GmailSession.Failure.client) { try GmailSession.Store.decodeSecret(Data("wrong".utf8)) }
    }

    @MainActor @Test("A browser callback matches the state and the proof key, and never shows the code")
    func callback() async throws {
        let challenge = Mutex("")
        var browser: Task<Void, Error>?
        let params = try await GoogleDesktopOAuth.authorize(clientID: "test.apps.googleusercontent.com",
                                                             scopes: GmailSession.scopes, returnTo: "Sjel") { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func field(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
            #expect(url.host == "accounts.google.com" && field("access_type") == "offline")
            #expect(field("code_challenge_method") == "S256" && field("client_secret").isEmpty)
            challenge.withLock { $0 = field("code_challenge") }
            let redirect = field("redirect_uri"), state = field("state")
            guard redirect.hasPrefix("http://127.0.0.1:"), !state.isEmpty else { return false }
            browser = Task {
                let callback = URL(string: "\(redirect)/?code=fixture-code&state=\(state)")!
                let (data, status) = try await googleHTTPS(URLRequest(url: callback))
                let text = String(decoding: data, as: UTF8.self)
                #expect(status == 200 && text.contains("Sjel") && !text.contains("fixture-code"))
            }
            return true
        }
        try await #require(browser).value
        let verifier = try #require(params["code_verifier"])
        let expected = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        #expect(params["code"] == "fixture-code" && expected == challenge.withLock { $0 })
    }
}
