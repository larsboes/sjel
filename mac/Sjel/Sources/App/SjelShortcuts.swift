import AppIntents
import Foundation
import SjelKit

/// A Shortcut can receive a link from the Mac Share menu without opening the workspace.
struct SaveReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Save to Reading"
    static let description = IntentDescription("Save a link for later and compare it with tools you use.")
    static let openAppWhenRun = false

    @Parameter(title: "Link") var link: URL
    @Parameter(title: "Reason") var reason: String?

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let item = SharedItem(kind: .reading, text: "", link: link, reason: reason ?? "")
        switch try await MacPlan.share(item) {
        case .saved: return .result(dialog: "Saved to Reading.")
        case .waiting: return .result(dialog: "Saved on this Mac. Open Sjel when connected to send it.")
        case .known(let name): return .result(dialog: "Already in Reading: \(name)")
        }
    }
}

/// Shortcuts, Spotlight and Siri: save a task, an idea or a note without opening a window. `PlanCapture` (SjelKit) reads the words.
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
        let done = try await PlanBooks.capture(text, kind: PlanCapture.Kind(rawValue: kind.rawValue), store: SjelPaths.records) { try VaultCapture.captureToInbox($0, vaultRoot: SjelPaths.vault) }
        return .result(dialog: "\(done)")
    }
}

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
        AppShortcut(intent: CaptureIntent(),
                    phrases: ["Capture in \(.applicationName)", "New task in \(.applicationName)", "New idea in \(.applicationName)"],
                    shortTitle: "Capture", systemImageName: "plus.circle")
        AppShortcut(intent: LogToJournalIntent(),
                    phrases: ["Log in \(.applicationName)", "Log to \(.applicationName) journal"],
                    shortTitle: "Log", systemImageName: "book.pages")
        AppShortcut(intent: CompareCalendarExportsIntent(), phrases: ["Compare calendar exports in \(.applicationName)"],
                    shortTitle: "Compare Calendar Exports", systemImageName: "calendar.badge.checkmark")
    }
}
