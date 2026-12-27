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
    private let editing: MoodEntry?
    private let inset = ConcentricRectangle(corners: .concentric(minimum: .fixed(SjelRadius.inset)), isUniform: true)
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss

    /// Kept until the check-in is saved or cancelled, because a link can replace the open sheet.
    @AppStorage("checkIn.draftNote") private var draftNote = ""
    @State private var editDraft = CheckInDraft()
    @State private var editNote = ""
    @State private var saving = false
    @State private var saveFailed = false

    init(store: ReflectStore, initialMood: MoodLevel? = nil, editing: MoodEntry? = nil) {
        self.store = store
        self.initialMood = initialMood
        self.editing = editing
        if let editing {
            _editDraft = State(initialValue: CheckInDraft(
                mood: editing.mood,
                emotions: Set(editing.emotions),
                triggers: Set(editing.triggers)
            ))
            _editNote = State(initialValue: editing.note)
        }
    }

    private var activeDraft: Binding<CheckInDraft> {
        editing != nil ? $editDraft : $store.checkInDraft
    }

    private var activeNote: Binding<String> {
        editing != nil ? $editNote : $draftNote
    }

    private var mood: MoodLevel { activeDraft.wrappedValue.mood ?? .good }

    private func close() {
        if editing == nil {
            store.checkInDraft = CheckInDraft()
            draftNote = ""
        }
        dismiss()
    }

    var body: some View {
        NavigationStack {
            SjelGroupPage(hour: TodayClock.hour) {
                if vault.root == nil {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(editing == nil ? "No vault selected. New check-ins stay on this device until you choose a vault."
                             : "Only check-ins still on this device can change without a vault.")
                            .font(.caption)
                            .foregroundStyle(.primary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.14), in: inset)
                    .overlay(inset.stroke(Color.orange.opacity(0.35), lineWidth: 1))
                }

                SjelGroup(editing == nil ? "How are you feeling now?" : "How did you feel?") {
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 6))
                    layout {
                        ForEach(MoodLevel.allCases) { level in
                            let selected = mood == level
                            Button {
                                withAnimation(.spring(response: 0.25)) { activeDraft.wrappedValue.mood = level }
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
                                    in: inset
                                )
                                .overlay(
                                    inset.stroke(selected ? level.accentColor.adaptive : .clear, lineWidth: 1.5)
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
                    selection: activeDraft.emotions,
                    customText: activeDraft.customEmotion,
                    placeholder: "Add emotion…",
                    accent: mood.accentColor.adaptive
                )

                chipSection(
                    title: "Triggers & Context",
                    options: ReflectDefaults.triggers,
                    selection: activeDraft.triggers,
                    customText: activeDraft.customTrigger,
                    placeholder: "Add trigger…",
                    accent: mood.accentColor.adaptive
                )

                SjelGroup("Note (optional)") {
                    TextField("Anything worth remembering…", text: activeNote, axis: .vertical)
                        .lineLimit(3...6)
                        .accessibilityIdentifier("checkIn.note")
                        .padding(.vertical, SjelSpacing.s)
                }
            }
            .navigationTitle(editing == nil ? "Check-In" : "Edit Check-In")
            .onAppear {
                if editing == nil, let initialMood { store.checkInDraft.mood = initialMood }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: close)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task { await save() }
                    }
                    .fontWeight(.semibold)
                }
            }
            .alert("Check-in not saved", isPresented: $saveFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(store.lastError ?? "Try again.")
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
    }

    private func save() async {
        defer { saving = false }
        let emotions = activeDraft.wrappedValue.emotions.sorted()
        let triggers = activeDraft.wrappedValue.triggers.sorted()
        let note = activeNote.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved: Bool
        if let editing {
            let updated = MoodEntry(id: editing.id, date: editing.date, mood: mood,
                                    emotions: emotions, triggers: triggers, note: note)
            saved = await store.updateEntry(editing, with: updated, vault: vault)
        } else {
            saved = await store.logMood(vault: vault, mood: mood, emotions: emotions, triggers: triggers, note: note)
        }
        if saved { close() } else { saveFailed = true }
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
