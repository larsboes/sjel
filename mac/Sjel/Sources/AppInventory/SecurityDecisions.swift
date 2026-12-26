import CryptoKit
import os
import SwiftUI

/// A cached queue is for display only. Actions always use the live project list.
struct SecurityDecisions: Sendable {
    /// A security fix in an `auto` project that no rule can apply, grouped across repositories.
    struct ManualFix: Identifiable, Sendable {
        var id: String { "\(package)@\(fix)" }
        let package: String
        let fix: String
        let current: String
        var severity: String
        let reason: String
        /// `prepare.py` keys (`project:package:version`) with their projects.
        var targets: [(key: String, project: DeveloperProjectItem, update: ProjectPackageUpdate)]
    }

    /// Manual fixes that touch the same projects, shown as one card. `reason` is set when every fix
    /// gives the same reason, so the card states it once instead of once per package.
    struct ManualFixGroup: Identifiable, Sendable {
        let projects: [String]
        let fixes: [ManualFix]
        var id: String { projects.joined(separator: "\n") }
        var reason: String? { Set(fixes.map(\.reason)).count == 1 ? fixes.first?.reason : nil }
        var critical: Bool { fixes.contains { $0.severity == "critical" } }
    }

    /// Groups `triage.manual` by project set, keeping the queue's severity order.
    var manualGroups: [ManualFixGroup] {
        var order: [[String]] = []
        var groups: [[String]: [ManualFix]] = [:]
        for fix in triage.manual {
            let key = Set(fix.targets.map(\.project.displayName)).sorted()
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(fix)
        }
        return order.map { ManualFixGroup(projects: $0, fixes: groups[$0]!) }
    }

    /// The update rows the queue splits into "needs you" and "handled".
    struct UpdateTriage: Sendable {
        var manual: [ManualFix] = []
        var waitingUpstream: [ManualFix] = []
        var automatic = 0
        var reportOnly = 0
    }

    let scan: SecurityScanSummary?
    let triage: UpdateTriage
    let preparedEvents: [AutopilotStatus.Event]
    let otherEvents: [AutopilotStatus.Event]
    let packageIssue: Bool
    /// Project counts per group from the last project list, in the scanner's group order.
    let projectGroups: [ProjectGroupSummary]

    var digestItems: [SecurityDigestItem] { scan?.digest?.items ?? [] }
    var count: Int { digestItems.count + preparedEvents.count + triage.manual.count + otherEvents.count }
    var issue: String? {
        guard let scan else { return "Run a full scan to check this Mac." }
        if let issue = scan.reportIssue { return issue }
        return packageIssue ? "Open Needs You to refresh the project list." : nil
    }
    var badge: Int { count + (issue == nil ? 0 : 1) }
    var urgent: Bool {
        scan?.digest?.status == "urgent" || digestItems.contains(where: \.hardGate)
            || otherEvents.contains(where: { $0.severity == "urgent" })
            || triage.manual.contains(where: { $0.severity == "critical" })
    }
    // A new decision must not inherit yesterday's or another finding's snooze.
    var snoozeID: String {
        let keys = digestItems.map(\.stableID) + triage.manual.map(\.id)
            + preparedEvents.map(\.key) + otherEvents.map(\.key)
        let hash = SHA256.hash(data: Data(keys.sorted().joined(separator: "\n").utf8))
        return "security-" + Data(hash).base64EncodedString()
    }
    /// The Needs You header: what the decisions are about, in list order. One decision keeps its
    /// full title; more name their subjects (target, package or project) and how many follow.
    var headline: String? {
        let titles = preparedEvents.map(\.title) + digestItems.map(\.title)
            + manualGroups.flatMap(\.fixes).map { "\($0.package) \($0.current) → \($0.fix)" } + otherEvents.map(\.title)
        guard titles.count > 1 else { return titles.first }
        let subjects = preparedEvents.map { $0.project.isEmpty ? $0.title : $0.project } + digestItems.map(\.target)
            + manualGroups.flatMap(\.fixes).map(\.package) + otherEvents.map { $0.project.isEmpty ? $0.title : $0.project }
        let rest = subjects.count - 2
        return "Decide on \(subjects[0])" + (rest == 0 ? " and \(subjects[1])" : ", \(subjects[1]) and \(rest) more")
    }

    var firstTitle: String {
        if let item = digestItems.first { return item.title }
        if let event = otherEvents.first ?? preparedEvents.first { return event.title }
        guard let fix = triage.manual.first else { return "Review the latest scan." }
        return "\(fix.package) · \(fix.current) → \(fix.fix)"
    }

    init(scan: SecurityScanSummary?, projects: ProjectsOverviewSnapshot?, autopilot: AutopilotStatus?, brewCount: Int = 0) {
        self.scan = scan
        packageIssue = projects == nil
        projectGroups = projects?.groups ?? []
        preparedEvents = (autopilot?.events ?? []).filter { $0.kind == "prepared" }
        otherEvents = (autopilot?.events ?? []).filter { !$0.seen && $0.severity != "info" && $0.kind != "prepared" }
        triage = Self.updateTriage(projects, prepared: Set(preparedEvents.map(\.prepared)), brewCount: brewCount)
    }

    private struct FileStamp: Equatable {
        let mtime: TimeInterval?
        let size: Int?
    }

    private struct CacheEntry {
        let folder: URL
        let stamps: [FileStamp]
        let loadedAt: ContinuousClock.Instant
        let value: SecurityDecisions
    }

    private static let cache = OSAllocatedUnfairLock<CacheEntry?>(initialState: nil)

    private static func fileStamps(in folder: URL) -> [FileStamp] {
        [SecurityDigestSummary.fileName, "scan.json", "autopilot.json"].map { name in
            let values = try? folder.appending(path: name).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            return FileStamp(mtime: values?.contentModificationDate?.timeIntervalSinceReferenceDate, size: values?.fileSize)
        }
    }

    /// Short-TTL cache backed by file mtime/size stamps so back-to-back callers on launch
    /// (`MenuBarExtra`, `SjelWindow`, `TodayDashboardView`) share one disk read and JSON parse.
    static func loadCached(folder: URL = AppInventoryScanner.securityFolder, maxAge: TimeInterval = 5) -> Self {
        let stamps = fileStamps(in: folder)
        let now = ContinuousClock.now
        if let hit = cache.withLock({ entry -> SecurityDecisions? in
            guard let entry, entry.folder == folder, entry.stamps == stamps,
                  now - entry.loadedAt < .seconds(maxAge) else { return nil }
            return entry.value
        }) {
            return hit
        }
        let fresh = load(folder: folder)
        cache.withLock { $0 = CacheEntry(folder: folder, stamps: stamps, loadedAt: now, value: fresh) }
        return fresh
    }

    static func load(folder: URL = AppInventoryScanner.securityFolder) -> Self {
        let data = try? Data(contentsOf: folder.appending(path: SecurityDigestSummary.fileName))
        let scan = AppInventoryScanner.loadSecurityOverview(folder: folder, digest: data.flatMap(SecurityDigestSummary.decode))
        let projects = data.flatMap { projectPreview($0, scan: scan) }
        return Self(scan: scan, projects: projects, autopilot: AppInventoryScanner.loadAutopilot(folder: folder))
    }

    static func loadProjectPreview(folder: URL = AppInventoryScanner.securityFolder, scan: SecurityScanSummary) -> ProjectsOverviewSnapshot? {
        (try? Data(contentsOf: folder.appending(path: SecurityDigestSummary.fileName))).flatMap { projectPreview($0, scan: scan) }
    }

    private static func projectPreview(_ data: Data, scan: SecurityScanSummary) -> ProjectsOverviewSnapshot? {
        // The projects share the file and the generation with the decoded digest; null means unknown.
        guard let generation = scan.digest?.generation,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["generation"] as? String == generation,
              let projects = json["projects"] as? [[String: Any]],
              projects.allSatisfy({ project in
                  guard project["name"] is String, project["policy"] is String,
                        let updates = project["updates"] as? [[String: Any]] else { return false }
                  return updates.allSatisfy {
                      $0["kind"] as? String == "security" && $0["package"] is String
                          && ($0["route"] as? String).flatMap(UpdateRoute.init(rawValue:)) != nil
                  }
              }) else { return nil }
        return AppInventoryScanner.parseProjectsOverviewObject(json)
    }

    /// Groups project updates by `route`, which `route_update` in `security/projects_overview.py`
    /// sets. An update without a route is shown as a manual fix, never hidden.
    private static func updateTriage(_ projectsOverview: ProjectsOverviewSnapshot?, prepared: Set<String>, brewCount: Int) -> UpdateTriage {
        var result = UpdateTriage()
        var manual: [String: ManualFix] = [:]
        var waiting: [String: ManualFix] = [:]
        for project in projectsOverview?.projects ?? [] {
            for u in project.updates {
                let route = u.route ?? .you
                switch route {
                case .snoozed, .ignored, .routine: continue
                case .report: result.reportOnly += 1; continue
                case .automatic: result.automatic += 1; continue
                case .you, .upstream: break
                }
                let key = "\(project.name):\(u.package):\(u.latest)"
                if prepared.contains(key) { continue }
                let id = "\(u.package)@\(u.latest)"
                let waits = route == .upstream
                let reason = u.route == nil ? "Sjel could not read who acts on this update. Refresh the project list." : u.reason
                var entry = (waits ? waiting[id] : manual[id]) ?? ManualFix(
                    package: u.package, fix: u.latest, current: u.current, severity: u.severity,
                    reason: reason, targets: []
                )
                if u.severity == "critical" { entry.severity = "critical" }
                entry.targets.append((key, project, u))
                if waits { waiting[id] = entry } else { manual[id] = entry }
            }
        }
        result.automatic += brewCount
        let rank = ["critical": 0, "high": 1]
        result.manual = manual.values.sorted { (rank[$0.severity] ?? 2, $0.id) < (rank[$1.severity] ?? 2, $1.id) }
        result.waitingUpstream = waiting.values.sorted { $0.package < $1.package }
        return result
    }
}

/// One item of Needs You, in display order. The walk-through steps through these, and
/// `sjel://decision/<id>` selects one. IDs stay stable across reloads while the item is open.
enum NeedsYouStep: Identifiable, Sendable {
    case prepared(AutopilotStatus.Event)
    case finding(SecurityDigestItem)
    case manual(SecurityDecisions.ManualFixGroup)
    case event(AutopilotStatus.Event)

    var id: String {
        switch self {
        case .prepared(let event): "prepared:\(event.key)"
        case .finding(let item): "finding:\(item.stableID)"
        case .manual(let group): "manual:\(group.fixes.map(\.id).joined(separator: ","))"
        case .event(let event): "event:\(event.key)"
        }
    }

    var title: String {
        switch self {
        case .prepared(let event), .event(let event): event.title
        case .finding(let item): item.title
        case .manual(let group):
            group.fixes.count == 1
                ? "Update \(group.fixes[0].package) in \(group.projects.joined(separator: ", "))"
                : "\(group.fixes.count) updates in \(group.projects.joined(separator: ", "))"
        }
    }

    /// The status icon of its one-line row.
    var icon: (name: String, tint: Color) {
        switch self {
        case .prepared(let event): event.branch.isEmpty ? ("questionmark.circle", .orange) : ("arrow.triangle.merge", .accentColor)
        case .finding(let item): item.hardGate ? ("exclamationmark.shield.fill", .red) : ("shield.lefthalf.filled", .orange)
        case .manual(let group): ("wrench.adjustable", group.critical ? .red : .orange)
        case .event(let event): ("clock.arrow.circlepath", event.severity == "urgent" ? .red : .orange)
        }
    }

    /// What to do next, for the walk-through and the inspector. The row itself shows the why.
    var guidance: String {
        switch self {
        case .prepared(let event):
            event.branch.isEmpty
                ? "Preparing the branch failed. Retry, or dismiss it to snooze this version."
                : "Show the diff. Land it as a local commit, or discard it. Nothing is pushed."
        case .finding(let item):
            item.autoFixable
                ? "Preview the fix, then apply it. A rescan checks the result."
                : item.answers?.isEmpty == false
                ? "Check what changed, then answer. The answer counts only for what this scan found."
                : "Check what changed, then record a verdict so the next scan knows your decision."
        case .manual:
            "No rule can apply this update. Prepare a branch with pi, review it, then land it. Or snooze this version."
        case .event:
            "Read the details. Mark it as seen when you know what happened."
        }
    }

    /// Why the item needs a person, in one or two sentences.
    var why: String {
        switch self {
        case .prepared: "A branch with the update is ready. Review the diff, then land or discard it."
        case .event(let event): event.detail
        case .finding(let item): item.why
        case .manual(let group): group.reason ?? group.fixes.map { "\($0.package): \($0.reason)" }.joined(separator: "\n")
        }
    }
}

extension SecurityDecisions {
    /// The items in the order Needs You lists them.
    var steps: [NeedsYouStep] {
        preparedEvents.map(NeedsYouStep.prepared)
            + digestItems.map(NeedsYouStep.finding)
            + manualGroups.map(NeedsYouStep.manual)
            + otherEvents.map(NeedsYouStep.event)
    }
}

/// One row of the Needs You list. Verdicts that lapsed for the same reason share a row.
/// The walk-through and links still use the single `steps`.
enum NeedsYouRow: Identifiable, Sendable {
    /// Why a recorded verdict no longer counts. The raw values are alert kinds from `security/triage.py`.
    /// Drift alerts are not here: each one is a change to look at on its own.
    enum LapseReason: String, Sendable {
        case expired = "verdict-expired"
        case newVersion = "version-pin"

        func title(_ count: Int) -> String {
            switch self {
            case .expired: "\(count) verdicts reached their revisit date"
            case .newVersion: "\(count) verdicts are for an older version"
            }
        }
    }

    case step(NeedsYouStep)
    /// Two or more findings, in step order.
    case lapsed(LapseReason, [NeedsYouStep])

    var id: String {
        switch self {
        case .step(let step): step.id
        case .lapsed(let reason, _): "lapsed:\(reason.rawValue)"
        }
    }
}

extension NeedsYouStep {
    /// Set when the item is only a verdict to renew. A hard gate always keeps its own row.
    var lapseReason: NeedsYouRow.LapseReason? {
        guard case .finding(let item) = self, !item.hardGate else { return nil }
        return item.kind.flatMap(NeedsYouRow.LapseReason.init)
    }
}

extension SecurityDecisions {
    /// The open decisions about any of these Stack packages, such as `npm:react`, in list order.
    static func steps(_ steps: [NeedsYouStep], forPackages identifiers: [String], evidence: SecurityEvidence? = nil) -> [NeedsYouStep] {
        let packages = identifiers.map(parsePackageIdentifier).filter { !$0.rawName.isEmpty }
        guard !packages.isEmpty else { return [] }
        return steps.filter { step in
            packages.contains { stepMatches(step, kind: $0.kind, rawName: $0.rawName, evidence: evidence) }
        }
    }

    private static func parsePackageIdentifier(_ identifier: String) -> (kind: String, rawName: String) {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return ("", trimmed) }
        let kind = String(trimmed[..<colon]).lowercased()
        let name = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (kind, name)
    }

    private static func normalizePackageName(_ name: String, kind: String) -> String {
        let lower = name.lowercased()
        return kind == "pypi" ? lower.replacingOccurrences(of: "_", with: "-") : lower
    }

    private static func ecosystemGroup(_ value: String) -> String? {
        switch value.lowercased() {
        case "npm", "bun", "pnpm", "yarn", "node", "javascript": "npm"
        case "pypi", "python", "uv": "pypi"
        case "cargo", "rust": "cargo"
        case "go": "go"
        case "swift": "swift"
        case "brew", "homebrew", "cask": "brew"
        default: nil
        }
    }

    private static func ecosystemsCompatible(kind: String, updateEcosystem: String) -> Bool {
        guard let pkgGroup = ecosystemGroup(kind), let updateGroup = ecosystemGroup(updateEcosystem) else {
            return true
        }
        return pkgGroup == updateGroup
    }

    private static func stepMatches(
        _ step: NeedsYouStep,
        kind: String,
        rawName: String,
        evidence: SecurityEvidence?
    ) -> Bool {
        let normalized = normalizePackageName(rawName, kind: kind)
        switch step {
        case .manual(let group):
            return group.fixes.contains { fix in
                guard normalizePackageName(fix.package, kind: kind) == normalized else { return false }
                guard !fix.targets.isEmpty else { return true }
                return fix.targets.contains { ecosystemsCompatible(kind: kind, updateEcosystem: $0.update.ecosystem) }
            }
        case .prepared(let event):
            let parts = event.prepared.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { return false }
            let pkg = parts.dropFirst().dropLast().joined(separator: ":")
            return normalizePackageName(pkg, kind: kind) == normalized
        case .finding(let item):
            if kind == "brew" {
                return item.target.caseInsensitiveCompare("brew/\(rawName)") == .orderedSame
                    || item.target.caseInsensitiveCompare(rawName) == .orderedSame
            }
            if kind == "app" {
                return item.target.caseInsensitiveCompare(rawName) == .orderedSame
                    || item.target.caseInsensitiveCompare("\(rawName).app") == .orderedSame
            }
            if let evidence, let targetEvidence = evidence.byTarget[item.target] {
                return targetEvidence.findings.contains {
                    normalizePackageName($0.package, kind: kind) == normalized
                }
            }
            return containsStandaloneToken(item.title, token: rawName)
        case .event:
            return false
        }
    }

    private static func containsStandaloneToken(_ text: String, token: String) -> Bool {
        let lowerText = text.lowercased()
        let lowerToken = token.lowercased()
        guard !lowerToken.isEmpty else { return false }
        func isTokenChar(_ ch: Character) -> Bool {
            ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "@" || ch == "/" || ch == "."
        }
        var searchStart = lowerText.startIndex
        while let range = lowerText.range(of: lowerToken, range: searchStart..<lowerText.endIndex) {
            let beforeOK = range.lowerBound == lowerText.startIndex || !isTokenChar(lowerText[lowerText.index(before: range.lowerBound)])
            let afterOK = range.upperBound == lowerText.endIndex || !isTokenChar(lowerText[range.upperBound])
            if beforeOK && afterOK { return true }
            searchStart = range.upperBound
        }
        return false
    }

    /// `steps` as list rows. A group sits where its first item was. Every step is in exactly one row.
    static func rows(_ steps: [NeedsYouStep]) -> [NeedsYouRow] {
        let groups = Dictionary(grouping: steps.filter { $0.lapseReason != nil }, by: { $0.lapseReason! })
        var placed: Set<NeedsYouRow.LapseReason> = []
        return steps.compactMap { step in
            guard let reason = step.lapseReason, let group = groups[reason], group.count > 1 else { return .step(step) }
            return placed.insert(reason).inserted ? .lapsed(reason, group) : nil
        }
    }
}
