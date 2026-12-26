import Foundation
import Synchronization
import Testing
@testable import HomelabKit

@MainActor @Suite struct PushTests {
    static let base = URL(string: "https://node.invalid/push/")!
    static let pushNode = HomelabNode(name: "node-a", statusURL: URL(string: "https://node.invalid/status.json")!, pushURL: base)
    static let quietNode = HomelabNode(name: "node-b", statusURL: URL(string: "https://pc.invalid/status.json")!)
    static let messageID = String(repeating: "0a", count: 16)

    /// Records each request and answers with `status` and `body`.
    final class Recorder: Sendable {
        let requests = Mutex<[URLRequest]>([])
        let status: Int
        let body: Data

        init(status: Int = 200, body: Data = Data("{}".utf8)) {
            self.status = status
            self.body = body
        }

        var client: PushClient {
            PushClient { request in
                self.requests.withLock { $0.append(request) }
                return (self.body, HTTPURLResponse(url: request.url!, statusCode: self.status, httpVersion: nil, headerFields: nil)!)
            }
        }

        var all: [URLRequest] { requests.withLock { $0 } }
    }

    static func defaults() -> UserDefaults {
        let name = "push-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    static func routes() -> PushRoutes { PushRoutes(suite: "push-tests-routes-\(UUID().uuidString)") }

    func push(_ recorder: Recorder, routes: PushRoutes = PushTests.routes(), authorized: Bool = true,
              registered: (@MainActor () -> Void)? = nil) -> HomelabPush {
        HomelabPush(defaults: Self.defaults(), routes: routes, client: recorder.client, environment: .sandbox,
                    nodes: { [Self.pushNode, Self.quietNode] }, authorize: { authorized },
                    registerRemote: registered ?? {})
    }

    @Test func directoryReadsThePushURL() throws {
        let data = Data("""
        {"schema":1,"nodes":[
          {"name":"node-a","description":"","status_url":"https://a.invalid/status.json","push_url":"https://a.invalid/push/"},
          {"name":"node-b","description":"","status_url":"https://b.invalid/status.json"}]}
        """.utf8)
        let nodes = try NodeDirectory.nodes(from: data)
        #expect(nodes.map(\.pushURL) == [URL(string: "https://a.invalid/push/"), nil])
    }

    @Test func environmentComesFromTheProfile() {
        func profile(_ aps: String?) -> Data {
            let entitlements = aps.map { "<key>aps-environment</key><string>\($0)</string>" } ?? ""
            return Data("binary\u{0}<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Entitlements</key><dict>\(entitlements)</dict></dict></plist>\u{0}sig".utf8)
        }
        #expect(PushEnvironment.from(provisioningProfile: profile("development")) == .sandbox)
        #expect(PushEnvironment.from(provisioningProfile: profile("production")) == .production)
        #expect(PushEnvironment.from(provisioningProfile: profile(nil)) == .production)
        #expect(PushEnvironment.from(provisioningProfile: nil) == .production)
    }

    @Test func referenceNeedsNodeAndHexID() {
        #expect(PushReference(userInfo: ["homelab": ["node": "node-a", "id": Self.messageID]]) == PushReference(userInfo: ["homelab": ["node": "node-a", "id": Self.messageID]]))
        #expect(PushReference(userInfo: ["homelab": ["node": "node-a", "id": Self.messageID]])?.node == "node-a")
        #expect(PushReference(userInfo: ["aps": ["alert": "x"]]) == nil)
        #expect(PushReference(userInfo: ["homelab": ["node": "node-a", "id": "../devices"]]) == nil)
        #expect(PushReference(userInfo: ["homelab": ["id": Self.messageID]]) == nil)
    }

    @Test func registersWithEachPushNode() async throws {
        let recorder = Recorder()
        let routes = Self.routes()
        var asked = 0
        let push = push(recorder, routes: routes) { asked += 1 }
        await push.setEnabled(true)
        #expect(asked == 1 && push.isEnabled && push.state == .registering)
        await push.didRegister(deviceToken: Data([0xab, 0x01]))
        #expect(push.state == .registered(nodes: 1))
        let request = try #require(recorder.all.first)
        #expect(recorder.all.count == 1)
        #expect(request.url == Self.base.appending(path: "devices"))
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "X-Sjel") == "1")
        let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
        #expect(body == ["token": "ab01", "environment": "sandbox"])
        #expect(routes.url(for: "node-a") == Self.base)
        #expect(routes.url(for: "node-b") == nil)
    }

    @Test func refusedRegistrationShows() async {
        let push = push(Recorder(status: 403))
        await push.setEnabled(true)
        await push.didRegister(deviceToken: Data([1]))
        #expect(push.state == .failed("node-a: Not allowed from this device or login."))
    }

    @Test func deniedPermissionStaysOff() async {
        var asked = 0
        let push = push(Recorder(), authorized: false) { asked += 1 }
        await push.setEnabled(true)
        #expect(!push.isEnabled && asked == 0)
        await push.didRegister(deviceToken: Data([1]))
        #expect(push.state != .registered(nodes: 1))
    }

    @Test func turningOffUnregisters() async throws {
        let recorder = Recorder()
        let push = push(recorder)
        await push.setEnabled(true)
        await push.didRegister(deviceToken: Data([0xff]))
        await push.setEnabled(false)
        #expect(push.state == .off && !push.isEnabled)
        let last = try #require(recorder.all.last)
        #expect(last.url == Self.base.appending(path: "devices/remove"))
        #expect(try JSONDecoder().decode([String: String].self, from: try #require(last.httpBody)) == ["token": "ff"])
    }

    @Test func extensionResolvesTheText() async throws {
        let routes = Self.routes()
        routes.save([Self.pushNode])
        let message = Data("""
        {"id":"\(Self.messageID)","node":"node-a","title":"node-a: alerts changed","body":"New warning: Disk 81 % full.","at":1}
        """.utf8)
        let recorder = Recorder(body: message)
        let reference = try #require(PushReference(userInfo: ["homelab": ["node": "node-a", "id": Self.messageID]]))
        let resolved = await PushContent.resolve(reference, routes: routes, client: recorder.client)
        #expect(resolved?.body == "New warning: Disk 81 % full.")
        #expect(recorder.all.first?.url == Self.base.appending(path: "messages/\(Self.messageID)"))
        #expect(recorder.all.first?.httpMethod == "GET")

        // Another node's message, an unknown node or no answer keeps the generic alert.
        let other = try #require(PushReference(userInfo: ["homelab": ["node": "node-b", "id": Self.messageID]]))
        #expect(await PushContent.resolve(other, routes: routes, client: recorder.client) == nil)
        let wrongID = try #require(PushReference(userInfo: ["homelab": ["node": "node-a", "id": String(repeating: "1", count: 32)]]))
        #expect(await PushContent.resolve(wrongID, routes: routes, client: recorder.client) == nil)
        #expect(await PushContent.resolve(reference, routes: routes, client: Recorder(status: 404).client) == nil)
    }
}
