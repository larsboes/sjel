import SjelKit
import SwiftUI

/// The unsaved check-in. The store holds it, because a link can replace the open sheet.
struct CheckInDraft: Equatable {
    var mood: MoodLevel?
    var emotions: Set<String> = []
    var triggers: Set<String> = []
    var customEmotion = ""
    var customTrigger = ""
}

struct MoodCheckInSheet: View {
    @Environment(Vault.self) var vault
    @Bindable var store: ReflectStore
    private let initialMood: MoodLevel?
    @Environment(\.dismiss) private var dismiss

    /// Kept until the check-in is saved or cancelled, because a link can replace the open sheet.
    @AppStorage("checkIn.draftNote") private var note = ""

    init(store: ReflectStore, initialMood: MoodLevel? = nil) {
        self.store = store
        self.initialMood = initialMood
    }

    private var mood: MoodLevel { store.checkInDraft.mood ?? .good }

    private func close() {
        store.checkInDraft = CheckInDraft()
        note = ""
        dismiss()
    }

    var body: some View {
        NavigationStack {
            SjelGroupPage(hour: TodayClock.hour) {
                if vault.root == nil {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("No vault selected. Check-ins will stay local until you pick a vault in the Library.")
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
                }

                SjelGroup("How are you feeling now?") {
                    HStack(spacing: 6) {
                        ForEach(MoodLevel.allCases) { level in
                            let selected = mood == level
                            Button {
                                withAnimation(.spring(response: 0.25)) { store.checkInDraft.mood = level }
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: level.systemImage)
                                        .font(.subheadline)
                                    Text(level.title)
                                        .font(.caption2.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(
                                    selected ? level.accentColor.adaptive.opacity(0.32) : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(selected ? level.accentColor.adaptive : .clear, lineWidth: 1.5)
                                )
                                .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, SjelSpacing.s)
                }

                chipSection(
                    title: "Emotions",
                    options: ReflectDefaults.emotions,
                    selection: $store.checkInDraft.emotions,
                    customText: $store.checkInDraft.customEmotion,
                    placeholder: "Add emotion…",
                    accent: mood.accentColor.adaptive
                )

                chipSection(
                    title: "Triggers & Context",
                    options: ReflectDefaults.triggers,
                    selection: $store.checkInDraft.triggers,
                    customText: $store.checkInDraft.customTrigger,
                    placeholder: "Add trigger…",
                    accent: mood.accentColor.adaptive
                )

                SjelGroup("Note (optional)") {
                    TextField("Anything worth remembering…", text: $note, axis: .vertical)
                        .lineLimit(3...6)
                        .accessibilityIdentifier("checkIn.note")
                        .padding(.vertical, SjelSpacing.s)
                }
            }
            .navigationTitle("Check-In")
            .onAppear { if let initialMood { store.checkInDraft.mood = initialMood } }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: close)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.logMood(
                            vault: vault,
                            mood: mood,
                            emotions: Array(store.checkInDraft.emotions).sorted(),
                            triggers: Array(store.checkInDraft.triggers).sorted(),
                            note: note
                        )
                        close()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func chipSection(
        title: String,
        options: [String],
        selection: Binding<Set<String>>,
        customText: Binding<String>,
        placeholder: String,
        accent: Color
    ) -> some View {
        let allOptions = Array(Set(options).union(selection.wrappedValue)).sorted()
        return SjelGroup(title) {
            FlowLayout(spacing: 8) {
                ForEach(allOptions, id: \.self) { item in
                    let isSelected = selection.wrappedValue.contains(item)
                    SjelChip(item, tint: accent, isSelected: isSelected) {
                        if isSelected { selection.wrappedValue.remove(item) } else { selection.wrappedValue.insert(item) }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, SjelSpacing.s)
            HStack {
                let commitCustom = {
                    let clean = customText.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    selection.wrappedValue.insert(clean)
                    customText.wrappedValue = ""
                }
                TextField(placeholder, text: customText)
                    .submitLabel(.done)
                    .onSubmit(commitCustom)
                Button("Add", action: commitCustom)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            .frame(minHeight: 44)
        }
    }
}
