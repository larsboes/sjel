import Foundation

/// Everything across Sjel that waits for a decision. Today's **Needs you** shows the daily items;
/// **Weekly Sweep** shows every source, cleared or not. Both read the same `Facts`, so they count alike.
/// `DecisionQueueLoader.swift` reads the facts; this file only ranks them, so tests need no live data.
enum DecisionQueue {
    enum Source: String, CaseIterable, Sendable {
        case security, coverage, nightlyGate, sjelUpdate, backup, photos, photoBatch, vaultInbox, projectUpdates

        /// Daily sources appear on Today. Weekly sources wait for the sweep.
        /// An unfinished photo batch is work in progress, not a decision; Today offers **Resume photos** instead.
        /// A Sjel rebuild is not a decision either: the window's update banner owns it.
        var isDaily: Bool { ![.sjelUpdate, .photoBatch, .vaultInbox, .projectUpdates].contains(self) }

        var title: String {
            switch self {
            case .security: "Security decisions"
            case .coverage: "Scan coverage"
            case .nightlyGate: "Nightly checks"
            case .sjelUpdate: "Deploy Sjel"
            case .backup: "Vault backup"
            case .photos: "Photos due"
            case .photoBatch: "Photo batch"
            case .vaultInbox: "Vault inbox"
            case .projectUpdates: "Project updates"
            }
        }

        var systemImage: String {
            switch self {
            case .security: "shield.lefthalf.filled"
            case .coverage: "shield.slash"
            case .nightlyGate: "xmark.octagon"
            case .sjelUpdate: "shippingbox"
            case .backup: "externaldrive.badge.exclamationmark"
            case .photos: "photo.stack"
            case .photoBatch: "photo.on.rectangle.angled"
            case .vaultInbox: "tray.and.arrow.down"
            case .projectUpdates: "arrow.up.circle"
            }
        }

        var actionLabel: String {
            switch self {
            case .security: "Review"
            case .coverage: "Inspect"
            case .nightlyGate: "Show log"
            case .sjelUpdate: "Options"
            case .backup: "Run backup"
            case .photos: "Review"
            case .photoBatch: "Continue"
            case .vaultInbox: "Open inbox"
            case .projectUpdates: "Open projects"
            }
        }

        /// What the sweep shows when the source has nothing waiting.
        var clearText: String {
            switch self {
            case .security: "No security decisions."
            case .coverage: "The last scan covered every scope."
            case .nightlyGate: "No recent failure recorded."
            case .sjelUpdate: "The installed Mac build matches the checkout."
            case .backup: "A snapshot ran in the last 7 days."
            case .photos: "No Review Later items are due."
            case .photoBatch: "No unfinished Photo Review batch."
            case .vaultInbox: "Resources/Inbox is empty."
            case .projectUpdates: "No project updates ready."
            }
        }
    }

    /// What the loader read. Nil means "not read", which differs from zero.
    struct Facts: Sendable {
        var securityCount = 0
        var securityUrgent = false
        var securityFirstTitle = ""
        /// Changes when the set of findings changes, so a snooze never hides a new finding.
        var securitySnoozeID = "security"
        var coverageIssue: String?
        var nightlyGateFailure: String?
        var backupCompletedAt: Date?
        var photosDueLater = 0
        var photosBatchRemaining = 0
        var vaultInboxCount: Int?
        var projectUpdates: Int?
        var sjelUpdate: SjelUpdate?

        enum SjelUpdate: Sendable { case readyToInstall, changesAvailable }
    }

    struct Item: Identifiable, Sendable, Equatable {
        let source: Source
        /// The snooze key. Today stores it per day.
        let id: String
        let title: String
        let detail: String
        /// How many decisions the row stands for. Totals add these up.
        let count: Int
        let urgent: Bool
        let canSnooze: Bool
    }

    static let backupOverdueDays = 7

    /// Open items in display order: urgent first, then the order of `Source`.
    static func items(_ facts: Facts, now: Date = .now, calendar: Calendar = .current) -> [Item] {
        var items: [Item] = []
        if facts.securityCount > 0 {
            items.append(Item(
                source: .security, id: facts.securitySnoozeID,
                title: facts.securityCount == 1 ? "1 security decision" : "\(facts.securityCount) security decisions",
                detail: facts.securityFirstTitle, count: facts.securityCount,
                urgent: facts.securityUrgent, canSnooze: !facts.securityUrgent
            ))
        }
        if let issue = facts.coverageIssue {
            items.append(Item(source: .coverage, id: "coverage", title: "Check scan coverage", detail: issue,
                              count: 1, urgent: false, canSnooze: false))
        }
        if let failure = facts.nightlyGateFailure {
            items.append(Item(source: .nightlyGate, id: "nightly-gate", title: "Nightly check failed", detail: failure,
                              count: 1, urgent: false, canSnooze: true))
        }
        if let update = facts.sjelUpdate {
            items.append(Item(
                source: .sjelUpdate, id: "sjel-update",
                title: update == .readyToInstall ? "Sjel update ready" : "Sjel changes available",
                detail: update == .readyToInstall ? "The signed Mac build is ready to install." : "Choose where to build and install.",
                count: 1, urgent: false, canSnooze: true
            ))
        }
        if let completed = facts.backupCompletedAt,
           let days = calendar.dateComponents([.day], from: completed, to: now).day, days >= backupOverdueDays {
            items.append(Item(source: .backup, id: "vault-backup", title: "Backup overdue",
                              detail: "Last snapshot: \(days) days ago. Connect the backup drive first.",
                              count: 1, urgent: false, canSnooze: true))
        }
        if facts.photosDueLater > 0 {
            items.append(Item(source: .photos, id: "review-later", title: "Photos due for review",
                              detail: "\(facts.photosDueLater) saved for later", count: facts.photosDueLater,
                              urgent: false, canSnooze: true))
        }
        if facts.photosBatchRemaining > 0 {
            items.append(Item(source: .photoBatch, id: "photo-batch", title: "Unfinished photo batch",
                              detail: "\(facts.photosBatchRemaining) left in the current batch",
                              count: facts.photosBatchRemaining, urgent: false, canSnooze: true))
        }
        if let inbox = facts.vaultInboxCount, inbox > 0 {
            items.append(Item(source: .vaultInbox, id: "vault-inbox", title: "Vault inbox",
                              detail: "\(inbox) item\(inbox == 1 ? "" : "s") in Resources/Inbox", count: inbox,
                              urgent: false, canSnooze: true))
        }
        if let updates = facts.projectUpdates, updates > 0 {
            items.append(Item(source: .projectUpdates, id: "project-updates", title: "Project updates",
                              detail: "\(updates) ready for Update All", count: updates, urgent: false, canSnooze: true))
        }
        let order = Dictionary(uniqueKeysWithValues: Source.allCases.enumerated().map { ($1, $0) })
        return items.sorted { ($0.urgent ? 0 : 1, order[$0.source]!) < ($1.urgent ? 0 : 1, order[$1.source]!) }
    }

    /// Today's rows: daily sources that are not snoozed today. Urgent rows ignore a snooze.
    static func daily(_ items: [Item], snoozed: Set<String>) -> [Item] {
        items.filter { $0.source.isDaily && (!$0.canSnooze || !snoozed.contains($0.id)) }
    }
}
