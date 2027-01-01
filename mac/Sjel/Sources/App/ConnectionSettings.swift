import SjelKit
import SwiftUI

/// Mail and Settings share the last check. Returning from sign-in never loads mail.
@MainActor @Observable
final class ConnectionSettings {
    static let shared = ConnectionSettings()
    enum Tab { case general, appearance, today, screens, calendars, connections }
    enum State: String, Decodable {
        case unchecked, access, offline, missing, failed, connected
        case waiting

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
            case .waiting: "Finish signing in with Google in your browser."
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
    private let session: GmailSession
    private var login: Task<Void, Never>?

    init(tool: MailTool = .live, server: URL? = SjelPaths.webApp, session: GmailSession = .shared) {
        self.session = session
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
    }

    func open(_ destination: Tab, using action: OpenSettingsAction) {
        tab = destination
        action()
    }

    func needsLogin() { if !checkingMail { gmail = .access } }

    func reconnect() async {
        guard !checkingMail else { return }
        checkingMail = true
        missing = nil
        gmail = .waiting
        defer { checkingMail = false; login = nil }
        login = Task {
            do {
                try await session.connect()
                await inspect(check: false)
                await inspect(check: true)
            } catch is CancellationError {
                await inspect(check: false)
            } catch {
                gmail = .access
                missing = (error as? GmailSession.Failure)?.localizedDescription
                    ?? (error as? GoogleOAuthError)?.message ?? "Couldn’t sign in. Try again."
            }
        }
        await login?.value
    }

    func cancel() { login?.cancel() }

    func disconnect(review: MailReview = .shared) async {
        guard !checkingMail else { return }
        guard review.canSignOut else { missing = "Wait for the current mail action to finish."; return }
        checkingMail = true
        defer { checkingMail = false }
        do {
            try await session.disconnect()
            review.clearAccount()
            account = nil
            missing = nil
            gmail = .access
        } catch { missing = "Couldn’t remove the sign-in. Check Keychain and try again." }
    }

    func readAccount(check: Bool) async {
        guard !checkingMail else { return }
        checkingMail = true
        defer { checkingMail = false }
        await inspect(check: check)
    }

    private func inspect(check: Bool) async {
        struct Answer: Decodable { let state: State, account: String? }
        missing = nil
        switch await tool.run(check ? ["connection", "--check"] : ["connection"]) {
        case .failure(.missing(let message)):
            gmail = .missing
            missing = message
        case .failure(.access(let message)):
            gmail = .access
            missing = message
        case .failure(.offline): gmail = .offline
        case .failure: gmail = .failed
        case .success(let data):
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { gmail = .failed; return }
            if !check, gmail == .connected, answer.state == .unchecked, answer.account == account { return }
            if !check || answer.account != nil { account = answer.account }
            // Seeing an account does not resolve a denied Gmail grant.
            if !check, answer.state == .unchecked, gmail == .access, login == nil { return }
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
    @State private var removing = false

    var body: some View {
        Section("Accounts and services") {
            LabeledContent {
                HStack {
                    if settings.gmail == .waiting {
                        Button("Cancel") { settings.cancel() }
                    } else if settings.checkingMail {
                        ProgressView().controlSize(.small)
                    } else {
                        if settings.gmail == .access || settings.gmail == .failed {
                            Button(settings.account == nil ? "Sign In…" : "Reconnect…") { Task { await settings.reconnect() } }
                                .accessibilityIdentifier("sjel.gmail.reconnect")
                        }
                        if settings.account != nil {
                            Button("Check") { Task { await settings.readAccount(check: true) } }
                                .accessibilityLabel("Check Gmail")
                            Button("Sign Out…") { removing = true }
                                .confirmationDialog("Remove this Gmail sign-in from Sjel?", isPresented: $removing) {
                                    Button("Sign Out", role: .destructive) { Task { await settings.disconnect() } }
                                } message: {
                                    Text("This clears the current mail review and its undo history. Google keeps the grant.")
                                }
                        }
                    }
                }
            } label: {
                label("Gmail", detail: settings.account, state: settings.gmail, summary: settings.missing ??
                      (settings.account != nil && settings.gmail == .unchecked ? "Signed in. Check to verify access." : nil))
            }
            if settings.gmail == .access {
                Text("Sjel saves your sign-in in Keychain. It reads mail, changes labels and moves messages to and from Trash. Google’s permission also allows sending. Sjel never sends mail.")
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
