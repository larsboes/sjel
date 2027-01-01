import Foundation
import SwiftUI
import Testing
import Synchronization
@testable import Sjel

@MainActor @Suite("Keys in the settings")
struct KeysSettingsTests {
    /// What the command got, in place of the real keychain.
    private actor Calls {
        var seen: [(arguments: [String], input: Data?)] = []
        func add(_ arguments: [String], _ input: Data?) { seen.append((arguments, input)) }
    }

    @Test("The value goes to the command as input and never as an argument, and the list loads again")
    func savesThroughTheCommand() async throws {
        let calls = Calls()
        let list = Data(#"[{"id": "A_KEY", "title": "A_KEY", "used_by": "", "is_variable": true, "account_name": null, "get_it": null, "locked": null, "saved": true, "saved_on": "2030-01-02"}]"#.utf8)
        let model = KeysModel { arguments, input in
            await calls.add(arguments, input)
            return .init(exitCode: 0, stdout: list, stderr: Data())
        }
        #expect(await model.save("A_KEY", account: "", value: "sesame"))
        let seen = await calls.seen
        #expect(seen.map(\.arguments) == [["set", "A_KEY"], ["list", "--json"]])
        #expect(seen[0].input == Data("sesame".utf8))
        #expect(model.keys == [SavedKey(id: "A_KEY", title: "A_KEY", isVariable: true, saved: true, savedOn: "2030-01-02")])
    }

    @Test("A refusal shows the words of the command and keeps the list")
    func showsARefusal() async {
        let model = KeysModel { _, _ in .init(exitCode: 1, stdout: Data(), stderr: Data("error: Give --account.\n".utf8)) }
        #expect(await !model.save("a-key", account: "", value: "x"))
        #expect(model.problem == "Give --account." && model.keys == nil)
    }

    @Test("A command can read its input to the end")
    func passesInput() throws {
        #expect(try Subprocess.run("/bin/cat", arguments: [], input: Data("one line".utf8)).stdoutText == "one line")
    }

    @Test("The page draws saved, missing and locked keys")
    func draws() async throws {
        let list = Data(#"""
        [{"id": "alpha", "title": "Sample service", "used_by": "sample/", "is_variable": false, "saved": true, "saved_on": "2030-01-02"},
         {"id": "beta", "title": "Sample bank", "used_by": "finance/", "is_variable": false, "account_name": "Login name", "saved": false},
         {"id": "gamma", "title": "Sample backup", "used_by": "backup/", "is_variable": false, "locked": "It opens every existing backup.", "saved": true},
         {"id": "EXAMPLE_KEY", "title": "EXAMPLE_KEY", "used_by": "", "is_variable": true, "saved": true, "saved_on": "2030-01-02"}]
        """#.utf8)
        let model = KeysModel { _, _ in .init(exitCode: 0, stdout: list, stderr: Data()) }
        await model.load()
        let settings = ConnectionSettings(tool: MailTool { _ in .success(Data(#"{"state":"access","account":"mail@example.org"}"#.utf8)) },
                                          server: URL(string: "https://sjel.example"))
        await settings.readAccount(check: false)
        for scheme in [ColorScheme.light, .dark] {
            let image = try #require(TodaySnapshotTests.render(KeysSettingsView(model: model, settings: settings).form.frame(height: 640), width: 620, scheme: scheme))
            #expect(TodaySnapshotTests.colors(in: image) > 20)
            try TodaySnapshotTests.save(image, as: "settings-keys-\(scheme == .dark ? "dark" : "light")")
        }
        guard TodaySnapshotTests.keepsImages else { return }
        let empty = KeysModel { _, _ in .init(exitCode: 0, stdout: Data("[]".utf8), stderr: Data()) }
        await empty.load()
        for state in ["connected", "offline", "missing"] {
            let sample = ConnectionSettings(tool: MailTool { _ in
                .success(Data(#"{"state":"\#(state)","account":null}"#.utf8))
            }, server: nil)
            await sample.readAccount(check: true)
            let view = KeysSettingsView(model: empty, settings: sample).form.frame(height: 640).dynamicTypeSize(.accessibility5)
            let image = try #require(TodaySnapshotTests.render(view, width: 620, scheme: .dark))
            try TodaySnapshotTests.save(image, as: "settings-\(state)")
        }
    }

    @Test("Only a check reads Gmail. Login asks for exactly the commands used by Mail.")
    func reconnect() async {
        let calls = Mutex<[[String]]>([])
        let settings = ConnectionSettings(tool: MailTool { arguments in
            calls.withLock { $0.append(arguments) }
            return .success(Data((arguments.contains("--check")
                ? #"{"state":"connected","account":"mail@example.org"}"#
                : #"{"state":"access","account":null}"#).utf8))
        }, server: nil, launch: { arguments in calls.withLock { $0.append(arguments) } })
        await settings.readAccount(check: false)
        #expect(settings.gmail == .access)
        await settings.reconnect()
        await settings.reconnect()
        #expect(settings.gmail == .waiting)
        await settings.readAccount(check: true)
        #expect(settings.gmail == .connected && settings.account == "mail@example.org")
        #expect(calls.withLock { $0 } == [
            ["connection"],
            ["gwscli", "auth", "login", "gmail search_threads", "gmail get_thread",
             "gmail update_message_labels", "gmail trash_message", "gmail untrash_message"],
            ["connection", "--check"],
        ])
    }

    @Test("A missing pane, failed status or unknown answer never proves access")
    func failure() async {
        let settings = ConnectionSettings(tool: MailTool { _ in .success(Data("{}".utf8)) }, server: nil,
                                          launch: { _ in throw RexPane.Failure(errorDescription: "private") })
        await settings.reconnect()
        #expect(settings.gmail == .unavailable && !settings.gmail.summary.contains("private"))
        await settings.readAccount(check: true)
        #expect(settings.gmail == .failed)
        settings.needsLogin()
        #expect(settings.gmail == .access)
    }

    @Test("Mail can lose its grant while the local account is still present")
    func denied() async {
        let settings = ConnectionSettings(tool: MailTool { _ in
            .success(Data(#"{"state":"unchecked","account":"mail@example.org"}"#.utf8))
        }, server: nil)
        settings.needsLogin()
        await settings.readAccount(check: false)
        #expect(settings.gmail == .access && settings.account == "mail@example.org")
    }

    @Test("A server must answer the health check, not a sign-in page")
    func web() async {
        let settings = ConnectionSettings(server: URL(string: "https://sample@sjel.example/base?test=1#detail"))
        #expect(settings.webSettings?.absoluteString == "https://sjel.example/base/settings")
        #expect(ConnectionSettings(server: URL(string: "file:///test")).webSettings == nil)
        for (code, text, state) in [(200, #"{"status":"ok"}"#, ConnectionSettings.State.connected),
                                    (200, "<html/>", .failed), (403, "", .access)] {
            await settings.checkWeb { request in
                #expect(request.url?.absoluteString == "https://sjel.example/base/healthz" && request.httpMethod == "GET")
                return (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
            #expect(settings.web == state)
        }
        await settings.checkWeb { _ in throw URLError(.notConnectedToInternet) }
        #expect(settings.web == .offline)
    }
}
