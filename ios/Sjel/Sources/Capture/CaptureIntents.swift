import AppIntents
import Foundation
import SjelKit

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
