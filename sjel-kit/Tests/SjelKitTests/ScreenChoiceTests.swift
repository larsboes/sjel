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

    @Test func nativeOnlyIsSavedAndKeepsTheOtherChoices() throws {
        let name = "sjel-screens-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let choice = ScreenChoice(defaults: defaults)
        #expect(choice.mix == .both, "nothing saved is the default")
        choice.show(false, "goals", byDefault: true)
        choice.show(true, "atlas", byDefault: false)

        choice.mix = .nativeOnly
        #expect(ScreenChoice(defaults: defaults).isNativeOnly, "it survives a relaunch")
        #expect(!choice.isShown("goals", byDefault: true) && choice.isShown("atlas", byDefault: false), "it starts with the same choices")
        #expect(choice.isShown("goals", byDefault: true, standsIn: true), "the native screen shows for its web page")
        choice.show(false, "goals", byDefault: true, standsIn: true)
        choice.show(false, "atlas", byDefault: false)
        choice.show(true, "week", byDefault: false)
        let again = ScreenChoice(defaults: defaults)
        #expect(!again.isShown("goals", byDefault: true, standsIn: true) && !again.isShown("atlas", byDefault: false) && again.isShown("week", byDefault: false))

        again.mix = .both
        #expect(!again.isShown("goals", byDefault: true) && again.isShown("atlas", byDefault: false) && !again.isShown("week", byDefault: false), "the choices are back")
        #expect(defaults.object(forKey: "sjel.screens.mix") == nil, "the default is not saved")
        defaults.set("later", forKey: "sjel.screens.mix")
        #expect(ScreenChoice(defaults: defaults).mix == .both, "a value of a newer version reads as the default")
    }
}
