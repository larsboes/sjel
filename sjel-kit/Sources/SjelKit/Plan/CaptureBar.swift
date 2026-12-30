import SwiftUI

/// One field for every thought: a task, an idea or a note. What it understood shows as chips, and a tap puts a part back into the words.
public struct CaptureBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var text: String
    @Binding var kind: PlanCapture.Kind
    @State private var ignoring: Set<PlanCapture.Part> = []
    @State private var isSaving = false
    @FocusState private var isFocused: Bool
    let kinds: [PlanCapture.Kind]
    let startsFocused: Bool
    let save: (PlanCapture, PlanCapture.Kind) async -> Bool

    /// - Parameter save: false keeps the text in the field.
    public init(text: Binding<String>, kind: Binding<PlanCapture.Kind>, kinds: [PlanCapture.Kind] = PlanCapture.Kind.allCases, startsFocused: Bool = false,
                save: @escaping (PlanCapture, PlanCapture.Kind) async -> Bool) {
        (_text, _kind, self.kinds, self.startsFocused, self.save) = (text, kind, kinds, startsFocused, save)
    }

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public var body: some View {
        // A note keeps its words as they are.
        let capture = PlanCapture(text, ignoring: kind == .note ? Set(PlanCapture.Part.allCases) : ignoring)
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if !capture.parts.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: SjelSpacing.s) {
                        ForEach(capture.parts, id: \.self) { part in
                            SjelChip(capture.label(part, now: .now), systemImage: symbol(part), size: .compact, isSelected: true) { ignoring.insert(part) }
                                .accessibilityHint("Puts it back into the words")
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .transition(.opacity)
            }
            HStack(spacing: SjelSpacing.m) {
                Menu {
                    Picker("Save as", selection: $kind) { ForEach(kinds) { Label($0.title, systemImage: $0.symbol).tag($0) } }.pickerStyle(.inline)
                } label: {
                    Image(systemName: kind.symbol).font(.title3).foregroundStyle(Color.accentColor).frame(width: 32, height: 32).contentShape(.rect)
                }
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .accessibilityLabel("Save as \(kind.title)")
                .accessibilityIdentifier("sjel.capture.kind")
                TextField(placeholder, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .focused($isFocused)
                    .submitLabel(.done)
                    .onSubmit { submit(capture) }
                    // A vertical field takes Return as a new line.
                    .onChange(of: text) { _, new in
                        if new.hasSuffix("\n") {
                            text = String(new.dropLast())
                            submit(capture)
                        }
                        if new.isEmpty { ignoring = [] }
                        if case (let said?, let words) = PlanCapture.said(new), kinds.contains(said) { (kind, text) = (said, words) }
                    }
                    .accessibilityIdentifier("sjel.capture.text")
                if !isEmpty {
                    Button("Save", systemImage: "arrow.up.circle.fill") { submit(capture) }
                        .labelStyle(.iconOnly).font(.title2).buttonStyle(SjelPress()).foregroundStyle(Color.accentColor)
                        .disabled(isSaving)
                        .accessibilityIdentifier("sjel.capture.save")
                }
            }
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.m)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: SjelRadius.tile, style: .continuous))
        .animation(SjelMotion.resolve(SjelMotion.state, reduceMotion: reduceMotion), value: capture.parts)
        .onAppear { if startsFocused { isFocused = true } }
    }

    private var placeholder: String {
        switch kind {
        case .task: "Water the plants tomorrow 9:00"
        case .idea: "An idea"
        case .note: "A note for the vault"
        }
    }

    private func symbol(_ part: PlanCapture.Part) -> String {
        switch part {
        case .day: "calendar"
        case .time: "bell"
        case .minutes: "timer"
        case .project: "number"
        case .priority: "flag"
        case .link: "link"
        }
    }

    private func submit(_ capture: PlanCapture) {
        guard !isEmpty, !isSaving else { return }
        isSaving = true
        Task {
            if await save(capture, kind) { (text, ignoring) = ("", []) }
            isSaving = false
        }
    }
}
