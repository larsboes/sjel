import Foundation
import Observation
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

// Alert notifications through Apple's push service. The node side is `modules/push.py` in the
// private homelab repository; its docs/operations.md section "Sjel push" holds the decision.
// Apple sees only a generic alert and a message ID. The Notification Service Extension fetches
// the text from the node over Tailscale (`PushContent`) and replaces the alert.

/// The APNs environment of this build. A development-signed build gets sandbox device tokens.
public enum PushEnvironment: String, Codable, Sendable {
    case sandbox, production

    /// Reads `aps-environment` from the embedded provisioning profile. A build without a profile
    /// (App Store, TestFlight) uses production.
    public static func from(provisioningProfile data: Data?) -> PushEnvironment {
        guard let data,
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil),
              let entitlements = (plist as? [String: Any])?["Entitlements"] as? [String: Any],
              let aps = entitlements["aps-environment"] as? String
        else { return .production }
        return aps == "development" ? .sandbox : .production
    }

    public static var current: PushEnvironment {
        let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        return from(provisioningProfile: url.flatMap { try? Data(contentsOf: $0) })
    }
}

/// The text the node keeps for one push (`GET push/messages/<id>`).
public struct PushMessage: Decodable, Sendable, Equatable {
    public var id: String
    public var node: String
    public var title: String
    public var body: String
    public var at: Int
}

/// Which message a push names: `{"homelab": {"node": …, "id": …}}` next to `aps`.
public struct PushReference: Sendable, Equatable {
    public var node: String
    public var id: String

    /// Nil for a push that did not come from a homelab node.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let homelab = userInfo["homelab"] as? [String: Any],
              let node = homelab["node"] as? String,
              let id = homelab["id"] as? String,
              id.count == 32, id.allSatisfy(\.isHexDigit)
        else { return nil }
        self.node = node
        self.id = id
    }
}

/// The node's `/push/` endpoint. Tailscale Serve sends the caller's identity; Sjel sends no credential.
public struct PushClient: Sendable {
    let send: HTTPTransport

    public init(send: @escaping HTTPTransport = HomelabHTTP.session) {
        self.send = send
    }

    func post(_ url: URL, _ body: [String: String]) async throws -> Int {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(MinecraftLiveClient.writeHeader.1, forHTTPHeaderField: MinecraftLiveClient.writeHeader.0)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (_, response) = try await send(request)
        if response.statusCode == 403 { throw MinecraftRequestError.notAllowed }
        guard response.statusCode == 200 else { throw MinecraftRequestError.status(response.statusCode, "The node") }
        return response.statusCode
    }

    public func register(token: String, environment: PushEnvironment, at base: URL) async throws {
        _ = try await post(base.appending(path: "devices"), ["token": token, "environment": environment.rawValue])
    }

    public func unregister(token: String, at base: URL) async throws {
        _ = try await post(base.appending(path: "devices/remove"), ["token": token])
    }

    /// Short timeout: the extension has about 30 seconds before iOS shows the generic alert.
    public func message(_ reference: PushReference, at base: URL) async throws -> PushMessage {
        var request = URLRequest(url: base.appending(path: "messages/\(reference.id)"), timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await send(request)
        guard response.statusCode == 200 else { throw MinecraftRequestError.status(response.statusCode, "The node") }
        let message = try JSONDecoder().decode(PushMessage.self, from: data)
        guard message.id == reference.id, message.node == reference.node else { throw URLError(.cannotParseResponse) }
        return message
    }
}

/// Node name to push endpoint, in the app group, so the extension can find the node of a push.
public struct PushRoutes: Sendable {
    public static let appGroupID = "group.io.github.larsboes.sjel"
    static let key = "homelab.push.routes"

    let suite: String?

    public init(suite: String? = PushRoutes.appGroupID) {
        self.suite = suite
    }

    var defaults: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func save(_ nodes: [HomelabNode]) {
        let routes = Dictionary(nodes.compactMap { node in node.pushURL.map { (node.name, $0.absoluteString) } }) { a, _ in a }
        defaults.set(routes, forKey: Self.key)
    }

    public func url(for node: String) -> URL? {
        (defaults.dictionary(forKey: Self.key)?[node] as? String).flatMap(URL.init(string:))
    }
}

public enum PushContent {
    /// The node's text for a homelab push. Nil when the node is unknown or does not answer;
    /// the notification then keeps its generic alert.
    public static func resolve(_ reference: PushReference, routes: PushRoutes = PushRoutes(),
                               client: PushClient = PushClient()) async -> PushMessage? {
        guard let base = routes.url(for: reference.node) else { return nil }
        return try? await client.message(reference, at: base)
    }
}

/// The Homelab toggle: asks for permission, registers this device with every node that sends
/// alert notifications, and unregisters when turned off.
@MainActor @Observable
public final class HomelabPush {
    public static let shared = HomelabPush()
    /// A tap on an alert notification opens this.
    public static let tapURL = URL(string: "sjel://homelab")!

    public enum State: Equatable, Sendable {
        case off
        case registering
        case registered(nodes: Int)
        case failed(String)
    }

    static let enabledKey = "homelab.push.enabled"
    static let tokenKey = "homelab.push.token"

    public private(set) var state: State
    public private(set) var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Self.enabledKey) }
    }

    /// The state in words, for a settings row.
    public var stateText: String {
        switch state {
        case .off: "A new, escalated or cleared alert notifies this iPhone and its Watch. Apple sees only “New homelab alert”; the text comes from the node over Tailscale."
        case .registering: "Registering with the nodes…"
        case .registered(let nodes): nodes == 1 ? "On. One node notifies this iPhone." : "On. \(nodes) nodes notify this iPhone."
        case .failed(let reason): reason
        }
    }

    private let defaults: UserDefaults
    private let routes: PushRoutes
    private let client: PushClient
    private let environment: PushEnvironment
    private let nodes: @MainActor () async -> [HomelabNode]
    private let authorize: @MainActor () async -> Bool
    private let registerRemote: @MainActor () -> Void

    public init(defaults: UserDefaults = .standard,
                routes: PushRoutes = PushRoutes(),
                client: PushClient = PushClient(),
                environment: PushEnvironment = .current,
                nodes: (@MainActor () async -> [HomelabNode])? = nil,
                authorize: (@MainActor () async -> Bool)? = nil,
                registerRemote: (@MainActor () -> Void)? = nil) {
        self.defaults = defaults
        self.routes = routes
        self.client = client
        self.environment = environment
        self.nodes = nodes ?? { await HomelabStore.shared.discoverNodes() }
        self.authorize = authorize ?? {
            (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        }
        self.registerRemote = registerRemote ?? {
            #if canImport(UIKit) && !os(watchOS)
            UIApplication.shared.registerForRemoteNotifications()
            #endif
        }
        let enabled = defaults.bool(forKey: Self.enabledKey)
        isEnabled = enabled
        state = enabled ? .registering : .off
    }

    public func setEnabled(_ on: Bool) async {
        if on {
            guard await authorize() else {
                state = .failed("Notifications are off for Sjel. Allow them in Settings.")
                return
            }
            isEnabled = true
            state = .registering
            registerRemote()
        } else {
            isEnabled = false
            state = .off
            guard let token = defaults.string(forKey: Self.tokenKey) else { return }
            for node in await nodes() {
                if let base = node.pushURL { try? await client.unregister(token: token, at: base) }
            }
        }
    }

    /// Call at launch. Apple can change the token, so Sjel asks for it at each launch.
    public func renewIfEnabled() {
        if isEnabled { registerRemote() }
    }

    /// From `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`.
    public func didRegister(deviceToken: Data) async {
        guard isEnabled else { return }
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        defaults.set(token, forKey: Self.tokenKey)
        let targets = await nodes().filter { $0.pushURL != nil }
        routes.save(targets)
        guard !targets.isEmpty else {
            state = .failed("No node sends alert notifications yet.")
            return
        }
        var registered = 0
        var problem: String?
        for node in targets {
            do {
                try await client.register(token: token, environment: environment, at: node.pushURL!)
                registered += 1
            } catch let error as URLError {
                problem = "\(node.name): \(HomelabStore.describe(error))"
            } catch {
                problem = "\(node.name): \(error.localizedDescription)"
            }
        }
        state = registered == targets.count ? .registered(nodes: registered) : .failed(problem ?? "Registration failed.")
    }

    public func didFail(_ error: Error) {
        state = .failed("Apple did not give a push token: \(error.localizedDescription)")
    }
}
