import AppIntents
import SjelKit

/// Shortcuts, Spotlight and Siri: add one bullet to the vault Inbox without opening a window.
/// The rules are in `VaultCapture` (SjelKit), shared with the iPhone.
struct CaptureToInboxIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture to Inbox"
    static let description = IntentDescription("Adds an idea, link or to-do as a bullet under Quick capture in the vault Inbox.")
    static let openAppWhenRun = false

    @Parameter(title: "Text", requestValueDialog: IntentDialog("Capture what?"))
    var text: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try VaultCapture.captureToInbox(text, vaultRoot: SjelPaths.vault)
        return .result(dialog: "Captured.")
    }
}

/// Shortcuts, Spotlight and Siri: add a timed line to this month's journal Log.
struct LogToJournalIntent: AppIntent {
    static let title: LocalizedStringResource = "Log to Journal"
    static let description = IntentDescription("Adds a line with the time to the Log section of this month's journal note.")
    static let openAppWhenRun = false

    @Parameter(title: "Text", requestValueDialog: IntentDialog("What happened?"))
    var text: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let month = try VaultCapture.logToJournal(text, vaultRoot: SjelPaths.vault)
        return .result(dialog: "Logged to \(month).")
    }
}

/// The app's only shortcuts provider; an app may declare one.
struct SjelShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CaptureToInboxIntent(),
                    phrases: ["Capture in \(.applicationName)", "Capture to \(.applicationName) Inbox"],
                    shortTitle: "Capture", systemImageName: "tray.and.arrow.down")
        AppShortcut(intent: LogToJournalIntent(),
                    phrases: ["Log in \(.applicationName)", "Log to \(.applicationName) journal"],
                    shortTitle: "Log", systemImageName: "book.pages")
        AppShortcut(intent: CompareCalendarExportsIntent(), phrases: ["Compare calendar exports in \(.applicationName)"],
                    shortTitle: "Compare Calendar Exports", systemImageName: "calendar.badge.checkmark")
    }
}
