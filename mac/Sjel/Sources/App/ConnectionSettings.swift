import SjelKit
import SwiftUI

/// Mail and Settings share the last check. Returning from sign-in never loads mail.
@MainActor @Observable
final class ConnectionSettings {
    static let shared = ConnectionSettings()
    enum Tab { case general, appearance, today, screens, calendars, connections }
    enum State: String, Decodable {
        case unchecked, access, offline, missing, failed, connected
        case waiting, unavailable

        var symbol: String {
            switch self {
            case .connected: "checkmark.circle"
            case .unchecked, .waiting: "circle.dotted"
            case .offline: "wifi.slash"
            default: "exclamationmark.circle"
            }
        }

        var summary: String {
            switch self {
            case .unchecked: "Not checked"
            case .connected: "Read access verified"
            case .access: "Sign-in required"
            case .offline: "No response. Check your connection."
            case .missing: "A required tool is missing."
            case .failed: "The check failed."
            case .waiting: "Finish signing in through Rex, then return to Sjel."
            case .unavailable: "Couldn’t open Rex. Check that Rex is installed."
            }
        }
    }

    var tab = Tab.general
    private(set) var gmail = State.unchecked
    private(set) var account: String?
    private(set) var web = State.unchecked
    private(set) var checkingMail = false
    private(set) var checkingWeb = false
    private(set) var missing: String?
    let server: URL?
    var webSettings: URL? { server?.appending(path: "settings") }
    private let tool: MailTool
    private let launch: @Sendable ([String]) throws -> Void

    init(tool: MailTool = .live, server: URL? = SjelPaths.webApp, launch: @escaping @Sendable ([String]) throws -> Void = { command in
        guard ProcessInfo.processInfo.environment["SJEL_VAULT"]?.isEmpty != false else { throw CancellationError() }
        try RexPane.open(command)
    }) {
        self.tool = tool
        self.server = server.flatMap { url in
            guard var base = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let scheme = base.scheme?.lowercased(), ["https", "http"].contains(scheme), base.host != nil else { return nil }
            base.user = nil
            base.password = nil
            base.query = nil
            base.fragment = nil
            return base.url
        }
        self.launch = launch
    }

    func open(_ destination: Tab, using action: OpenSettingsAction) {
        tab = destination
        action()
    }

    func needsLogin() { gmail = .access }

    func reconnect() async {
        guard !checkingMail, gmail != .waiting else { return }
        checkingMail = true
        defer { checkingMail = false }
        do {
            try await Task.detached { [launch] in
                try launch(["gwscli", "auth", "login", "gmail search_threads", "gmail get_thread",
                            "gmail update_message_labels", "gmail trash_message", "gmail untrash_message"])
            }.value
            gmail = .waiting
        } catch { gmail = .unavailable }
    }

    func readAccount(check: Bool) async {
        guard !checkingMail else { return }
        checkingMail = true
        defer { checkingMail = false }
        struct Answer: Decodable { let state: State, account: String? }
        missing = nil
        switch await tool.run(check ? ["connection", "--check"] : ["connection"]) {
        case .failure(.missing(let message)):
            gmail = .missing
            missing = message
        case .failure: gmail = .failed
        case .success(let data):
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { gmail = .failed; return }
            account = answer.account
            // Seeing an account does not resolve a denied Gmail grant.
            if !check, answer.state == .unchecked, gmail == .access { return }
            gmail = answer.state
            if gmail == .missing { missing = "Install gwscli to connect Gmail." }
        }
    }

    func checkWeb(send: RecordStore.Send = { try await URLSession.shared.data(for: $0) }) async {
        guard let server, !checkingWeb else { return }
        checkingWeb = true
        defer { checkingWeb = false }
        let request = URLRequest(url: server.appending(path: "healthz"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        struct Health: Decodable { let status: String }
        do {
            let (data, response) = try await send(request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 401, 403: web = .access
            case 200: web = (try? JSONDecoder().decode(Health.self, from: data).status) == "ok" ? .connected : .failed
            default: web = .failed
            }
        } catch { web = .offline }
    }
}

struct ConnectionSection: View {
    let settings: ConnectionSettings

    var body: some View {
        Section("Accounts and services") {
            LabeledContent {
                HStack {
                    if settings.checkingMail { ProgressView().controlSize(.small) }
                    if settings.gmail == .access || settings.gmail == .unavailable {
                        Button("Reconnect…") { Task { await settings.reconnect() } }
                            .accessibilityIdentifier("sjel.gmail.reconnect")
                    }
                    Button("Check") { Task { await settings.readAccount(check: true) } }
                        .accessibilityLabel("Check Gmail")
                }
                .disabled(settings.checkingMail)
            } label: {
                label("Gmail", detail: settings.account, state: settings.gmail, summary: settings.missing)
            }
            if settings.gmail == .access || settings.gmail == .waiting {
                Text("Google asks for access to read mail, change labels and move messages to Trash. Sjel checks access when you return.")
                    .font(.callout).foregroundStyle(SjelText.secondary)
            }
            LabeledContent {
                if let url = settings.webSettings {
                    HStack {
                        if settings.checkingWeb { ProgressView().controlSize(.small) }
                        Link("Open Settings", destination: url)
                            .help("Manage the Google Maps key on the server")
                        Button("Check") { Task { await settings.checkWeb() } }.disabled(settings.checkingWeb).accessibilityLabel("Check Sjel web app")
                    }
                }
            } label: {
                label("Sjel web app", detail: settings.server?.host(), state: settings.web,
                      summary: settings.server == nil ? "No server configured" : settings.web == .connected ? "Server reachable" : nil)
            }
        }
    }

    private func label(_ title: String, detail: String?, state: ConnectionSettings.State, summary: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            if let detail { Text(verbatim: detail).font(.callout).foregroundStyle(SjelText.secondary) }
            Label {
                Text(summary ?? state.summary).foregroundStyle(SjelText.secondary)
            } icon: {
                Image(systemName: state.symbol).foregroundStyle(state == .connected ? Color.green : state == .unchecked || state == .waiting ? .secondary : .orange)
            }
            .font(.callout)
        }
    }
}
