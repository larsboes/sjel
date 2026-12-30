import Foundation
@testable import SjelKit
import Testing

@MainActor @Suite struct ScreenChoiceTests {
    @Test func onlyAChangeIsSavedAndUnknownScreensStay() throws {
        let name = "sjel-screens-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["later": true], forKey: "sjel.screens")
        let choice = ScreenChoice(defaults: defaults)
        #expect(choice.isShown("goals", byDefault: true) && !choice.isShown("atlas", byDefault: false))

        choice.show(true, "atlas", byDefault: false)
        choice.show(false, "goals", byDefault: true)
        let again = ScreenChoice(defaults: defaults)
        #expect(again.isShown("atlas", byDefault: false) && !again.isShown("goals", byDefault: true))
        #expect(again.isShown("later", byDefault: false), "a screen of a newer version keeps its choice")

        again.show(true, "goals", byDefault: true)
        #expect(defaults.dictionary(forKey: "sjel.screens")?.keys.sorted() == ["atlas", "later"], "the default is not saved, so it can change")
    }
}
