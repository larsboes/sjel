import AppIntents
import Foundation
import SjelKit

/// Shortcuts, Action button and Siri: save a task, an idea or a note without opening the app. `PlanCapture` (SjelKit) reads the words,
/// so `Water the plants tomorrow 9:00` has its day and its alert. Without a connection the record waits on this iPhone.
struct CaptureIntent: AppIntent {
    enum Kind: String, AppEnum {
        case automatic, task, idea, note
        static let typeDisplayRepresentation: TypeDisplayRepresentation = "Kind"
        static let caseDisplayRepresentations: [Kind: DisplayRepresentation] = [.automatic: "From the Words", .task: "Task", .idea: "Idea", .note: "Note"]
    }
    static let title: LocalizedStringResource = "Capture"
    static let description = IntentDescription("Saves a task, an idea or a note. Say “Idea: …” or “Note: …” for the last two.")
    static let openAppWhenRun = false

    @Parameter(title: "Text", requestValueDialog: IntentDialog("What is it?"))
    var text: String
    @Parameter(title: "Save as", default: .automatic)
    var kind: Kind

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let done = try await PlanBooks.capture(text, kind: PlanCapture.Kind(rawValue: kind.rawValue), store: Vault.records) { try Vault().captureToInbox($0) }
        return .result(dialog: "\(done)")
    }
}

/// Shortcuts, Action button, Control Center and Siri: add one bullet to the vault Inbox
/// without opening any app. The rules are in `VaultCapture` (SjelKit), shared with the Mac.
struct CaptureToInboxIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture to Inbox"
    static let description = IntentDescription("Adds an idea, link or to-do as a bullet under Quick capture in the vault Inbox.")
    static let openAppWhenRun = false

    @Parameter(title: "Text", requestValueDialog: IntentDialog("Capture what?"))
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try Vault().captureToInbox(text)
        return .result(dialog: "Captured.")
    }
}

/// Shortcuts, Action button, Control Center and Siri: add a timed line to this month's journal Log.
struct LogToJournalIntent: AppIntent {
    static let title: LocalizedStringResource = "Log to Journal"
    static let description = IntentDescription("Adds a line with the time to the Log section of this month's journal note.")
    static let openAppWhenRun = false

    @Parameter(title: "Text", requestValueDialog: IntentDialog("What happened?"))
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let month = try Vault().logToJournal(text)
        return .result(dialog: "Logged to \(month).")
    }
}

extension Vault {
    func captureToInbox(_ text: String) throws {
        try withAccess { root in try VaultCapture.captureToInbox(text, vaultRoot: root) }
    }

    /// Returns the month note name, for example `2026-12`.
    @discardableResult
    func logToJournal(_ text: String, at date: Date = .now) throws -> String {
        try withAccess { root in try VaultCapture.logToJournal(text, at: date, vaultRoot: root) }
    }
}
