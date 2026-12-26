import AVFoundation
import SjelKit
import SwiftUI
import UIKit

/// Appends 1-line rhythm entries (Focus, Meditation, Sleep, Mood) to this month's journal note via `VaultCapture`.
@MainActor
enum VaultDailyLog {
    static func append(vault: Vault, entry: String, date: Date = Date()) {
        guard let root = vault.root else { return }
        Task.detached(priority: .utility) {
            Self.append(root: root, entry: entry, date: date)
        }
    }

    nonisolated static func append(root: URL, entry: String, date: Date = Date()) {
        _ = try? Vault.withAccess(root: root) { accessibleRoot in
            try VaultCapture.logToJournal(entry, at: date, vaultRoot: accessibleRoot)
        }
    }
}

/// The unsaved note. It stays on this iPhone until it is saved or cancelled, because a link can replace the open sheet.
enum QuickNoteDraft {
    static let title = "quickNote.draftTitle"
    static let body = "quickNote.draftBody"

    /// Writes to the defaults directly, because a transcript can arrive after the form has closed.
    static func append(_ text: String) {
        let old = UserDefaults.standard.string(forKey: body) ?? ""
        let isEmpty = old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        UserDefaults.standard.set(isEmpty ? text : old + "\n\n" + text, forKey: body)
    }

    static func discard() {
        UserDefaults.standard.removeObject(forKey: title)
        UserDefaults.standard.removeObject(forKey: body)
    }
}

/// 1-tap Voice or Text quick capture straight into `Resources/Inbox/`.
struct QuickNoteView: View {
    /// Opened with Dictate in the Capture menu.
    var startsDictation = false
    /// Held by the shell, so a transcript still arrives after a link replaces this form.
    let recording: QuickNoteRecording
    @Environment(Vault.self) var vault
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("quickNote.speechLanguage") private var language: QuickNoteTranscription.Language = .device

    @AppStorage(QuickNoteDraft.title) private var title = ""
    @AppStorage(QuickNoteDraft.body) private var bodyText = ""
    @State private var suggestedTags: [String] = []
    @State private var suggestingMeta = false
    @State private var saveError: String?
    @State private var savedConfirmation = false
    @State private var dismissTask: Task<Void, Never>?

    var body: some View {
        SjelForm(hour: TodayClock.hour) {
            Section("Quick Thought → Inbox") {
                TextField("Title (optional)", text: $title)
                ZStack(alignment: .topLeading) {
                    if bodyText.isEmpty {
                        Text("Write or dictate a note…")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $bodyText)
                        .frame(minHeight: 140)
                }
                if OnDeviceIntelligence.isAvailable,
                   !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack {
                        Button {
                            suggestMeta()
                        } label: {
                            Label(
                                suggestingMeta ? "Suggesting…" : "Suggest Title & Tags",
                                systemImage: "sparkles"
                            )
                        }
                        .disabled(suggestingMeta || savedConfirmation)
                        Spacer()
                        if !suggestedTags.isEmpty {
                            Text(suggestedTags.map { "#\($0)" }.joined(separator: " "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                Picker("Dictation language", selection: $language) {
                    ForEach(QuickNoteTranscription.Language.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .disabled(recording.phase != .idle || savedConfirmation)

                switch recording.phase {
                case .idle:
                    Button("Dictate Note", systemImage: "mic") {
                        saveError = nil
                        recording.start(language: language)
                    }
                    .disabled(savedConfirmation)
                case .recording:
                    Button("Stop & Transcribe", systemImage: "stop.circle", action: transcribeRecording)
                case .preparing, .transcribing:
                    Button("Cancel Dictation") { recording.cancel() }
                }

                if savedConfirmation {
                    Label("Saved to Vault Inbox", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                } else if let status = recording.phase.status ?? saveError ?? recording.errorMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(saveError != nil ? Color.red : Color.secondary)
                }

                Button("Save to Vault Inbox", action: saveNote)
                    .disabled(savedConfirmation || recording.phase != .idle || (bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .navigationTitle("Quick Capture")
        .onAppear {
            OnDeviceIntelligence.prewarmQuickNote()
            if startsDictation { recording.start(language: language) }
        }
        .onDisappear {
            keepRecording()
            dismissTask?.cancel()
            dismissTask = nil
            if savedConfirmation { QuickNoteDraft.discard() }
        }
        .onChange(of: recording.phase) { old, new in
            guard old == .transcribing, new == .idle, recording.errorMessage == nil, !bodyText.isEmpty,
                  title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, OnDeviceIntelligence.isAvailable else { return }
            suggestMeta()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { keepRecording() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.didBecomeInactiveNotification)) { _ in
            if recording.phase == .recording {
                transcribeRecording()
            }
        }
    }

    private func transcribeRecording() {
        recording.finish(onText: QuickNoteDraft.append)
    }

    /// Transcribes an interrupted recording into the draft. Cancel stops the recording first.
    private func keepRecording() {
        switch recording.phase {
        case .recording: transcribeRecording()
        case .preparing: recording.cancel()
        case .idle, .transcribing: break
        }
    }

    private func suggestMeta() {
        let source = bodyText
        suggestingMeta = true
        // Only fill a title the user hasn't typed; stop following the stream once they edit it.
        let fillsTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Task {
            defer { suggestingMeta = false }
            var streamedTitle: String? = fillsTitle ? title : nil
            _ = await OnDeviceIntelligence.streamQuickNoteMeta(for: source) { meta in
                // Cancel empties the draft. A late suggestion must not start a new one.
                guard !bodyText.isEmpty else { return }
                if let previous = streamedTitle, title == previous, !meta.title.isEmpty {
                    title = meta.title
                    streamedTitle = meta.title
                }
                if !meta.tags.isEmpty {
                    suggestedTags = meta.tags
                }
            }
        }
    }

    private func saveNote() {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBody = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let stamp = VaultDateFormatters.stamp.string(from: Date())
        let safeTitle = Vault.sanitizeFilename(cleanTitle, fallback: "Quick Note")

        let tagsYAML: String = if suggestedTags.isEmpty {
            ""
        } else {
            "\ntags:\n" + suggestedTags.map { "  - \($0)" }.joined(separator: "\n")
        }
        let path = "Resources/Inbox/\(stamp) \(safeTitle).md"
        let content = """
        ---
        type: note
        created: "\(Date.now.ISO8601Format())"
        source: sjel-ios\(tagsYAML)
        ---

        # \(cleanTitle.isEmpty ? "Quick Note" : cleanTitle)

        \(cleanBody)
        """
        do {
            try vault.createNote(path, text: content)
            saveError = nil
            savedConfirmation = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismissTask?.cancel()
            dismissTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled else { return }
                dismiss()
            }
        } catch {
            saveError = error.localizedDescription
        }
    }
}
