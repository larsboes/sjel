import Foundation
import SwiftUI
import Testing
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
        for scheme in [ColorScheme.light, .dark] {
            let image = try #require(TodaySnapshotTests.render(KeysSettingsView(model: model).frame(height: 640), width: 620, scheme: scheme))
            #expect(TodaySnapshotTests.colors(in: image) > 20)
            try TodaySnapshotTests.save(image, as: "settings-keys-\(scheme == .dark ? "dark" : "light")")
        }
    }
}
