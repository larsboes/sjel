import AppIntents
import Foundation
import SjelKit

/// Share sheet → "Save Reel" (a Shortcut that passes its input as Link). Asks for the note with
/// the keyboard already up, then writes the Reel note into the vault without opening any app.
struct SaveReelIntent: AppIntent {
    static let title: LocalizedStringResource = "Save Reel"
    static let description = IntentDescription("Save a Reel link and your note to the vault's Reels inbox.")
    static let openAppWhenRun = false

    @Parameter(title: "Link")
    var link: URL

    @Parameter(title: "Note", requestValueDialog: IntentDialog("Why save it?"))
    var note: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let name = try Vault().saveReel(link: link, note: note)
        return .result(dialog: "Saved: \(name)")
    }
}

/// Share sheet → "Add Event" (a Shortcut that passes its input as Link). Reads the page on this iPhone and saves the event as an open question.
struct AddEventIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Event from Link"
    static let description = IntentDescription("Reads an event page and saves it in Sjel, to answer Go, Maybe or Not later.")
    static let openAppWhenRun = false

    @Parameter(title: "Link", requestValueDialog: IntentDialog("Which event page?"))
    var link: URL

    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: "\(try await PlanBooks.addEvent(link, store: Vault.records))")
    }
}

struct SjelShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CaptureIntent(),
            phrases: ["Capture in \(.applicationName)", "New task in \(.applicationName)", "New idea in \(.applicationName)"],
            shortTitle: "Capture",
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: AddEventIntent(),
            phrases: ["Add event in \(.applicationName)"],
            shortTitle: "Add Event",
            systemImageName: "ticket"
        )
        AppShortcut(
            intent: LogToJournalIntent(),
            phrases: ["Log in \(.applicationName)", "Log to \(.applicationName) journal"],
            shortTitle: "Log",
            systemImageName: "book.pages"
        )
        AppShortcut(
            intent: SaveReelIntent(),
            phrases: ["Save Reel in \(.applicationName)"],
            shortTitle: "Save Reel",
            systemImageName: "film"
        )
        AppShortcut(
            intent: AddVocabIntent(),
            phrases: ["Add vocab word in \(.applicationName)"],
            shortTitle: "Add Vocab Word",
            systemImageName: "text.book.closed"
        )
        AppShortcut(
            intent: AddQuoteIntent(),
            phrases: ["Save quote in \(.applicationName)"],
            shortTitle: "Save Quote",
            systemImageName: "quote.opening"
        )
        AppShortcut(
            intent: AddAffirmationIntent(),
            phrases: ["Add affirmation in \(.applicationName)"],
            shortTitle: "Add Affirmation",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: ImportTicketIntent(),
            phrases: ["Import train ticket in \(.applicationName)"],
            shortTitle: "Import Ticket",
            systemImageName: "ticket.fill"
        )
    }
}
