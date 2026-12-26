import SjelKit
import SwiftUI
import Translation

struct AddLearningCardSheet: View {
    @Environment(Vault.self) var vault
    var store: ReflectStore
    @Environment(\.dismiss) private var dismiss

    enum EntryKind: String, CaseIterable, Identifiable {
        case vocab = "Vocab"
        case affirmation = "Affirmation"
        case quote = "Quote"

        var id: String { rawValue }
        var cardKind: VaultLearningCard.Kind {
            switch self {
            case .vocab: return .vocab
            case .affirmation: return .affirmation
            case .quote: return .quote
            }
        }
    }

    @State private var entryKind: EntryKind = .vocab
    @State private var titleText = ""
    @State private var snippetText = ""
    @State private var exampleText = ""
    @State private var tagText = ""
    @State private var showTranslation = false
    @State private var generatingExample = false
    var onAdded: (() -> Void)?

    private var canSave: Bool {
        let hasSnippet = !snippetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if entryKind == .vocab {
            return hasSnippet && !titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return hasSnippet
    }

    private var destinationNote: String {
        switch entryKind {
        case .vocab: return "Resources/Vocab.md"
        case .affirmation: return "Resources/Affirmations.md"
        case .quote: return "Resources/Quotes and one-liners.md"
        }
    }

    var body: some View {
        NavigationStack {
            SjelForm(hour: TodayClock.hour) {
                Section {
                    Picker("Type", selection: $entryKind) {
                        ForEach(EntryKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section(header: Text(entryKind == .vocab ? "Word & Meaning" : entryKind.rawValue)) {
                    if entryKind == .vocab {
                        TextField("Word or phrase", text: $titleText)
                        TextField("Definition or translation", text: $snippetText, axis: .vertical)
                            .lineLimit(2...4)
                        TextField("Example sentence (optional)", text: $exampleText, axis: .vertical)
                            .lineLimit(2...3)
                        TextField("Language or topic tag (optional)", text: $tagText)

                        if !titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            HStack(spacing: 12) {
                                Button("Translate", systemImage: "translate") {
                                    showTranslation = true
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)

                                if OnDeviceIntelligence.isAvailable {
                                    Button {
                                        generateVocabExample()
                                    } label: {
                                        Label(
                                            generatingExample ? "Writing…" : "Suggest Example",
                                            systemImage: "sparkles"
                                        )
                                    }
                                    .buttonStyle(.glass)
                                    .controlSize(.small)
                                    .disabled(generatingExample)
                                }
                            }
                        }
                    } else if entryKind == .affirmation {
                        TextField("Title (optional)", text: $titleText)
                        TextField("Affirmation…", text: $snippetText, axis: .vertical)
                            .lineLimit(3...6)
                    } else {
                        TextField("Quote…", text: $snippetText, axis: .vertical)
                            .lineLimit(3...6)
                        TextField("Attribution or title (optional)", text: $titleText)
                    }
                }

                Section {
                    Label("Saves to \(destinationNote)", systemImage: "folder")
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                }
            }
            .navigationTitle("Add to Vault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.addLearningCard(
                            vault: vault,
                            kind: entryKind.cardKind,
                            title: titleText,
                            snippet: snippetText,
                            example: exampleText,
                            tag: tagText
                        )
                        onAdded?()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSave)
                }
            }
        }
        .translationPresentation(isPresented: $showTranslation, text: titleText) { translated in
            if snippetText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                snippetText = translated
            }
        }
    }

    private func generateVocabExample() {
        let word = titleText
        let def = snippetText
        generatingExample = true
        Task {
            defer { generatingExample = false }
            if let sentence = await OnDeviceIntelligence.suggestVocabExample(word: word, definition: def) {
                exampleText = sentence
            }
        }
    }
}
