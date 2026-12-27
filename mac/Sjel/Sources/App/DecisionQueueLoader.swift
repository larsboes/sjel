import AppKit
import PhotoReviewKit
import SwiftUI

/// Reads the facts `DecisionQueue` ranks. Every reader is local and read-only, except the project
/// update count: it runs `security/projects_overview.py`, so only the Weekly Sweep asks for it.
struct DecisionQueueSnapshot: Sendable {
    var security: SecurityDecisions
    var reviewSession: ReviewSession?
    var facts: DecisionQueue.Facts

    /// `weekly` adds the vault inbox and project updates. Opening Today must not start a process.
    static func load(weekly: Bool, vault: URL = SjelPaths.vault) async -> Self {
        let local = await Task.detached(priority: .utility) { () -> Self in
            let security = SecurityDecisions.loadCached()
            let session = try? ReviewStore(url: SjelPaths.photoReviewState.appending(path: "session.json")).load()
            var facts = DecisionQueue.Facts()
            facts.securityCount = security.count
            facts.securityUrgent = security.urgent
            facts.securityFirstTitle = security.firstTitle
            facts.securitySnoozeID = security.snoozeID
            facts.coverageIssue = security.issue
            facts.nightlyGateFailure = lastNightlyGateFailure()
            facts.backupCompletedAt = lastBackupCompleted()
            facts.photosDueLater = countDueReviewLater(at: SjelPaths.photoReviewState.appending(path: "review-later.json"))
            facts.photosBatchRemaining = session.map { max(0, $0.page.ids.count - $0.marks.count) } ?? 0
            if weekly { facts.vaultInboxCount = countVaultInbox(vault.appending(path: "Resources/Inbox")) }
            return Self(security: security, reviewSession: session, facts: facts)
        }.value
        guard weekly else { return local }
        var snapshot = local
        snapshot.facts.projectUpdates = await AppInventoryScanner.loadProjectsOverview()?.updateAllCount
        return snapshot
    }

    nonisolated static func countDueReviewLater(at url: URL, now: Date = .now) -> Int {
        struct ReviewDayStub: Decodable { let year: Int; let month: Int; let day: Int }
        struct ReviewItemStub: Decodable { let reviewOn: ReviewDayStub? }
        struct DocStub: Decodable { let version: Int; let items: [ReviewItemStub] }
        guard let data = try? Data(contentsOf: url),
              let doc = try? JSONDecoder().decode(DocStub.self, from: data),
              doc.version == 1 else { return 0 }
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: now)
        let today = (parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        return doc.items.count { item in
            guard let d = item.reviewOn else { return false }
            return (d.year, d.month, d.day) <= today
        }
    }

    /// Files in `Resources/Inbox`, plus list lines in its `Inbox.md`. Nil when the folder is unreadable.
    nonisolated static func countVaultInbox(_ folder: URL) -> Int? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return nil }
        return entries.reduce(0) { count, url in
            guard url.lastPathComponent == "Inbox.md" else { return count + 1 }
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            return count + text.split(whereSeparator: \.isNewline)
                .count { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") }
        }
    }

    /// Summary of failing checks from the latest full (`--all`) gate run within the last 48 hours.
    nonisolated static func lastNightlyGateFailure(at file: URL? = nil, now: Date = .now) -> String? {
        let logURL: URL
        if let file {
            logURL = file
        } else if let state = ProcessInfo.processInfo.environment["SJEL_BUILD_STATE"], !state.isEmpty {
            logURL = URL(fileURLWithPath: state).appending(path: "gates.jsonl")
        } else {
            logURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/state/sjel/build/gates.jsonl")
        }
        guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return nil }
        struct CheckEntry: Decodable { let status: Int }
        struct GateEntry: Decodable {
            let at: String
            let mode: String
            let checks: [String: CheckEntry]
        }
        let decoder = JSONDecoder()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let cutoff = now.addingTimeInterval(-48 * 3600)

        for line in text.split(whereSeparator: \.isNewline).reversed() {
            guard let data = line.data(using: .utf8),
                  let entry = try? decoder.decode(GateEntry.self, from: data),
                  entry.mode == "--all" || entry.mode == "all" else { continue }
            guard let date = formatter.date(from: entry.at), date <= now else { continue }
            guard date >= cutoff else { return nil }
            let failed = entry.checks.filter { $0.value.status != 0 }.map(\.key).sorted()
            guard !failed.isEmpty else { return nil }
            let shown = failed.prefix(3).joined(separator: ", ")
            let suffix = failed.count > 3 ? " +\(failed.count - 3) more" : ""
            return failed.count == 1 ? "Failed: \(shown)" : "\(failed.count) checks failed: \(shown)\(suffix)"
        }
        return nil
    }

    /// The newest `completed.json` time of the vault backup snapshots.
    nonisolated static func lastBackupCompleted() -> Date? {
        let stateBase: URL
        if let xdg = ProcessInfo.processInfo.environment["XDG_STATE_HOME"], !xdg.isEmpty {
            stateBase = URL(fileURLWithPath: xdg)
        } else {
            stateBase = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/state")
        }
        let dir = stateBase.appending(path: "sjel/vault-backup")
        guard let subdirs = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return nil }

        let iso = ISO8601DateFormatter()
        return subdirs.compactMap { dir -> Date? in
            guard let data = try? Data(contentsOf: dir.appending(path: "completed.json")),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let text = obj["time"] as? String else { return nil }
            return iso.date(from: text)
        }.max()
    }
}

/// Runs a queue item's action. Today and Weekly Sweep share it, so a row does the same thing in both.
struct DecisionQueueActions {
    let openActions: () -> Void
    let openPhotos: () -> Void
    let openProjects: () -> Void

    @MainActor func perform(_ source: DecisionQueue.Source) {
        switch source {
        case .security, .coverage, .sjelUpdate: openActions()
        case .photos, .photoBatch: openPhotos()
        case .projectUpdates: openProjects()
        case .backup:
            do { try RexPane.open(["vault-backup/backup.sh"]) } catch { NSApp.presentError(error) }
        case .nightlyGate:
            do { try RexPane.open(["shell/gate-log"]) } catch { NSApp.presentError(error) }
        case .vaultInbox:
            var components = URLComponents(string: "obsidian://open")
            components?.queryItems = [
                URLQueryItem(name: "vault", value: SjelPaths.vault.lastPathComponent),
                URLQueryItem(name: "file", value: "Resources/Inbox/Inbox"),
            ]
            if let url = components?.url { NSWorkspace.shared.open(url) }
        }
    }
}

extension DecisionQueue.Item {
    var tint: Color {
        if urgent { return .red }
        switch source {
        case .security, .coverage, .backup, .nightlyGate: return .orange
        case .photos, .photoBatch: return .indigo
        case .vaultInbox: return .purple
        case .projectUpdates: return .blue
        case .sjelUpdate: return .secondary
        }
    }
}
