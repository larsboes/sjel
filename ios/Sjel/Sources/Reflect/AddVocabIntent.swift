import AppIntents
import Foundation
import LearningKit

/// Shortcuts / Spotlight action to add a vocabulary word straight into `Resources/Vocab.md` in Obsidian.
struct AddVocabIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Vocab Word"
    static let description = IntentDescription("Saves a new vocabulary word and meaning to Resources/Vocab.md in your Obsidian vault.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Word")
    var word: String

    @Parameter(title: "Meaning")
    var meaning: String

    @Parameter(title: "Example")
    var example: String?

    @Parameter(title: "Tag")
    var tag: String?

    init() {}

    init(word: String, meaning: String, example: String? = nil, tag: String? = nil) {
        self.word = word
        self.meaning = meaning
        self.example = example
        self.tag = tag
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let vault = Vault()
        let store = ReflectStore()
        store.addLearningCard(
            vault: vault,
            kind: .vocab,
            title: word,
            snippet: meaning,
            example: example ?? "",
            tag: tag ?? ""
        )
        return .result(dialog: "Saved “\(word)” to your Vocab deck.")
    }
}

/// Shortcuts / Share Sheet action to save a quote straight into Obsidian.
struct AddQuoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Quote to Vault"
    static let description = IntentDescription("Saves a quote or one-liner to your Obsidian vault.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Quote")
    var quote: String

    @Parameter(title: "Attribution")
    var attribution: String?

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let vault = Vault()
        let store = ReflectStore()
        store.addLearningCard(
            vault: vault,
            kind: .quote,
            title: attribution ?? "",
            snippet: quote
        )
        return .result(dialog: "Saved quote to your Vault.")
    }
}

/// Shortcuts action to save an affirmation straight into `Resources/Affirmations.md` in Obsidian.
struct AddAffirmationIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Affirmation"
    static let description = IntentDescription("Saves a personal affirmation to Resources/Affirmations.md in your Obsidian vault.")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Affirmation")
    var text: String

    @Parameter(title: "Title")
    var titleText: String?

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let vault = Vault()
        let store = ReflectStore()
        store.addLearningCard(
            vault: vault,
            kind: .affirmation,
            title: titleText ?? "",
            snippet: text
        )
        return .result(dialog: "Saved affirmation to your Vault.")
    }
}
