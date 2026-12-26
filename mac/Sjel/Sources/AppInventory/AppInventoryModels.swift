import Foundation

enum AppUsageStatus: String, Equatable, Sendable {
    case active = "Active"
    case rare = "Rare"
    case unused = "Unused"

    static func from(lastUsed: Date?, now: Date = Date()) -> AppUsageStatus {
        guard let lastUsed else { return .unused }
        let days = now.timeIntervalSince(lastUsed) / 86_400
        if days <= 30 { return .active }
        if days <= 90 { return .rare }
        return .unused
    }
}

struct KeepItemRecord: Decodable, Equatable, Sendable {
    let scope: String
    let name: String
}

struct ToolingRadarItem: Identifiable, Equatable, Sendable {
    var id: String { tool.lowercased() }
    let tool: String
    let category: String
    let status: String // watching | trying | adopted | passed
    let replaces: String
    let brew: String
    let url: String
    let notes: String
}

struct FeedTriageRadarItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let url: String
    let feed: String
    let published: String
    let score: Double
    let whyMatched: [String]
}

enum GlobalPackageManager: String, CaseIterable, Identifiable, Equatable, Sendable {
    case uvTool = "uv tool"
    case npmGlobal = "npm"
    case bunGlobal = "Bun"
    case cargo = "Cargo"
    case goBin = "Go"
    case uvPython = "uv Python"
    case appStore = "App Store"
    case zedExtension = "Zed"
    case vscodeExtension = "VS Code"
    case cursorExtension = "Cursor"
    case obsidianPlugin = "Obsidian"

    var isEditorExtension: Bool {
        [.zedExtension, .vscodeExtension, .cursorExtension, .obsidianPlugin].contains(self)
    }

    var id: String { rawValue }
}

struct GlobalPackageItem: Identifiable, Equatable, Sendable {
    /// With the path: two folders can hold a package of the same name.
    var id: String { "\(manager.rawValue):\(name):\(path)" }
    let manager: GlobalPackageManager
    let name: String
    let installedVersion: String
    let latestVersion: String?
    let detail: String
    let path: String

    var isOutdated: Bool { latestVersion != nil && latestVersion != installedVersion }
}

enum UpdateRiskLevel: String, Equatable, Sendable {
    case safe
    case review
    case breaking

    init(rawOrDefault raw: String) {
        self = UpdateRiskLevel(rawValue: raw.lowercased()) ?? .review
    }
}

struct UpdatePinItem: Identifiable, Decodable, Equatable, Sendable {
    let id: String
    let scope: String
    let target: String
    let package: String
    let version: String
    let reason: String
    let created: String?

    /// The pin that snoozes this version: the pin of the version itself, else one for every version.
    /// Same rule as `is_update_pinned` in `security/projects_overview.py`.
    static func active(in pins: [UpdatePinItem], scope: String, target: String = "", package: String, version: String) -> UpdatePinItem? {
        let matches = pins.filter {
            $0.scope == scope && $0.package == package && ($0.target.isEmpty || target.isEmpty || $0.target == target)
        }
        return matches.first { $0.version == version } ?? matches.first { $0.version.isEmpty || $0.version == "*" }
    }
}

struct InstalledAppItem: Identifiable, Equatable, Sendable {
    enum SignatureKind: String, Sendable {
        case apple = "Apple"
        case developerID = "Developer ID"
        case development = "Apple Dev"
        case adHoc = "Ad Hoc"
        case unsigned = "Unsigned"
    }

    let id: String
    let name: String
    let bundleID: String
    let version: String
    let path: String
    let signature: SignatureKind
    let isUserApp: Bool
    var lastUsedDate: Date? = nil
    var usageStatus: AppUsageStatus = .active
    var kept: Bool = false
    var isDuplicateInstall: Bool = false
}

struct BrewPackageItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let installedVersion: String
    let latestVersion: String?
    let isOutdated: Bool
    let isCask: Bool
    let isDeprecated: Bool
    let homepage: String?
    var usedBy: [String] = []
    var appBundleNames: [String] = []
    /// Where Homebrew installs the cask's apps. Empty when it does not say.
    var appPaths: [String] = []
    var isRunningApp: Bool = false
    var risk: UpdateRiskLevel = .safe
    var bump: String = "unknown"
    var impactReasons: [String] = []
    var snoozed: Bool = false
    var installedOnRequest: Bool = true
    var installedAsDependency: Bool = false
    var shellHistoryCount: Int = 0
    var kept: Bool = false

    var isOrphanDependency: Bool {
        !isCask && installedAsDependency && !installedOnRequest && usedBy.isEmpty
    }

    var isUnusedLeaf: Bool {
        !isCask && installedOnRequest && usedBy.isEmpty && shellHistoryCount == 0 && !kept
    }
}

struct LaunchAgentItem: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let path: String
    let scope: String
    var executablePath: String = ""
    var targetMissing: Bool = false
    var unusedAppName: String? = nil
    var kept: Bool = false
}

/// One row of `targets.csv`, written by `sjel/security/scan.py`.
struct SecurityTargetItem: Identifiable, Equatable, Sendable {
    var id: String { "\(kind):\(name)" }
    let name: String
    let kind: String
    let path: String
    let visibility: String
    let gatekeeper: String
    let components: Int
    let critical: Int
    let high: Int
    let medium: Int
    let low: Int
    /// -1 when gitleaks did not scan the target (it scans repositories only).
    let secrets: Int
    let error: String
    var version: String = ""
    var teamID: String = ""
    var hardenedRuntime: String = ""
    var riskyEntitlements: String = ""
    var supplyChainIssues: Int = 0

    /// Evidence with a name that `targets.csv` does not have, such as `dotfiles` and `agent-configs` in `security/scan.py`.
    /// It has no path, no update and no verdict of its own.
    static let evidenceKind = "evidence"
    var isEvidenceOnly: Bool { kind == Self.evidenceKind }

    var criticalHigh: Int { critical + high }
    /// Two or fewer components: grype found nothing it can read. Not the same as clean.
    var isScannable: Bool { components > 2 || kind == "brew" && name != "homebrew (all)" }
    var isArchived: Bool { name.hasPrefix("_archive/") }
}

/// One row of `findings.csv`.
struct SecurityFindingItem: Identifiable, Equatable, Sendable {
    var id: String { "\(target):\(package):\(version):\(vuln)" }
    let target: String
    let package: String
    let version: String
    let vuln: String
    let severity: String
    let fixedIn: String
    let epss: String
    let url: String
    let source: String
    let kev: Bool
    let malicious: Bool
    let priority: String
    /// The first path and the others, relative to the target. Empty for a match outside a project.
    var locations: [String] = []
    /// Other IDs of the same advisory, separated by spaces.
    var aliases = ""

    var hasFix: Bool { !fixedIn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var isCriticalOrHigh: Bool { severity == "critical" || severity == "high" }
}

/// One row of `secrets.csv` (never holds secret values).
struct SecuritySecretItem: Identifiable, Equatable, Sendable {
    var id: String { "\(repo):\(rule):\(file):\(line):\(commit)" }
    let repo: String
    let visibility: String
    let rule: String
    let file: String
    let line: Int
    let commit: String
    let date: String
}

/// One row of `supply_chain.csv`.
struct SecuritySupplyChainItem: Identifiable, Equatable, Sendable {
    var id: String { "\(target):\(category):\(location):\(detail)" }
    let target: String
    let category: String
    let severity: String
    let location: String
    let detail: String
}

/// One row of `posture.csv`.
struct SecurityPostureItem: Identifiable, Equatable, Sendable {
    var id: String { "\(category):\(subject):\(detail)" }
    let category: String
    let severity: String
    let subject: String
    let detail: String
}

/// One row of the `## Verdicts` table in `Security.md`.
struct SecurityVerdict: Equatable, Sendable {
    let target: String
    let verdict: String // ok, update, accept, replace, audit
    /// Every cell after the verdict, joined for display.
    let notes: String
    /// The Why cell alone. The Verdict sheet edits it; the Revisit cell is written separately.
    var why: String = ""
}

/// Scoped scan options passed to `security/scan.py --only ...`.
enum SecurityScanScope: String, CaseIterable, Identifiable, Sendable {
    case full = "Full Scan"
    case posture = "Quick Posture (~2s)"
    case apps = "Apps Only"
    case installed = "Homebrew & Tools"
    case repos = "Repositories"

    var id: String { rawValue }

    var onlyArgument: String? {
        switch self {
        case .full: nil
        case .posture: "posture"
        case .apps: "apps"
        case .installed: "installed"
        case .repos: "repos"
        }
    }
}

/// Detailed drift items parsed from `delta.json` so the UI can show exactly what changed.
struct SecurityDeltaDetails: Equatable, Sendable {
    struct TeamIDChange: Identifiable, Equatable, Sendable {
        var id: String { "\(target):\(from)->\(to)" }
        let target: String
        let from: String
        let to: String
    }

    struct PersistenceDrift: Identifiable, Equatable, Sendable {
        var id: String { "\(scope):\(path)" }
        let scope: String
        let label: String
        let path: String
    }

    struct ListenerDrift: Identifiable, Equatable, Sendable {
        var id: String { "\(subject):\(detail)" }
        let subject: String
        let detail: String
    }

    struct VerdictAlert: Identifiable, Equatable, Sendable {
        var id: String { "\(target):\(kind):\(detail)" }
        let target: String
        let kind: String
        let detail: String
    }

    var teamIDChanges: [TeamIDChange] = []
    var newPersistence: [PersistenceDrift] = []
    var modifiedPersistence: [PersistenceDrift] = []
    var newExposedListeners: [ListenerDrift] = []
    var verdictAlerts: [VerdictAlert] = []

    var isEmpty: Bool {
        teamIDChanges.isEmpty && newPersistence.isEmpty && modifiedPersistence.isEmpty
            && newExposedListeners.isEmpty && verdictAlerts.isEmpty
    }
}

struct ProjectPackageUpdate: Identifiable, Equatable, Sendable {
    var id: String { "\(kind):\(package):\(current):\(latest)" }
    let package: String
    let current: String
    let latest: String
    let ecosystem: String
    let kind: String // "security" | "routine"
    let severity: String
    let vuln: String
    var risk: UpdateRiskLevel = .review
    var bump: String = "unknown"
    var impactReasons: [String] = []
    var changelogURL: String = ""
    var isDev: Bool = false
    var autoUpdatable: Bool = true
    var ownerPath: String = ""
    var ownerPackage: String = ""
    var ownerLabel: String = ""
    var advisoryURL: String = ""
    var location: String = ""
    var snoozed: Bool = false
    /// Who acts, from `route_update` in `security/projects_overview.py`. Nil if the JSON lacks it.
    var route: UpdateRoute?
    /// Why the route is not automatic, for example the manual step. Empty for `automatic`.
    var reason: String = ""
}

/// The values of `ROUTES` in `security/projects_overview.py`.
enum UpdateRoute: String, Sendable {
    case automatic, you, upstream, report, ignored, routine, snoozed
}

/// One run of `security/autopilot.py`, read from `autopilot.json` in the security folder.
struct AutopilotStatus: Equatable, Sendable {
    struct Event: Identifiable, Equatable, Sendable {
        /// A key can come back at a later time.
        var id: String { "\(key)|\(time)|\(title)" }
        /// Empty when the file has none. Such an event cannot be marked as seen alone.
        let key: String
        let kind: String // auto, watch, upstream, tools, eol
        let severity: String // urgent, action, info
        let title: String
        let detail: String
        let project: String
        let time: String
        let seen: Bool
        /// Set on events for autopilot commits; `autopilot.py undo` reverts them.
        var repo = ""
        var commit = ""
        var undone = false
        var check = ""
        var knownFailures = 0
        var files: [String] = []
        var verification: [String] = []
        /// Set on agent-prepared fixes (`prepare.py`): the branch to land and the fix key.
        var branch = ""
        var prepared = ""

        /// The `autopilot.py` arguments that mark this event as seen. Nil when the event cannot be named.
        var seenArguments: [String]? {
            key.isEmpty || time.isEmpty ? nil : ["ack", "--key", key, "--time", time]
        }
    }

    /// The autopilot runs once a day. Older than this means the LaunchAgent stopped working.
    static let staleAfter: TimeInterval = 48 * 3600

    var lastRunDate: Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: lastRun)
    }

    func isStale(now: Date = Date()) -> Bool {
        guard let last = lastRunDate else { return true }
        return now.timeIntervalSince(last) > Self.staleAfter
    }

    /// The `autopilot.py` arguments that mark every event as seen.
    static let allSeenArguments = ["ack"]

    var lastRun = ""
    var unseen = 0
    var events: [Event] = []
}

struct DeveloperProjectItem: Identifiable, Equatable, Sendable {
    var id: String { path.isEmpty ? name : path }
    let name: String
    let displayName: String
    let group: String
    /// auto, watch, upstream, or ignore (`~/.config/sjel/update-policy.json`).
    var policy: String = "auto"
    let path: String
    let isSubproject: Bool
    let ecosystems: [String]
    let branch: String
    let dirtyCount: Int
    let aheadCount: Int
    let lastCommit: String
    var isDormant: Bool = false
    var reclaimableDirs: [String] = []
    var reclaimableBytes: Int64 = 0
    let securityVerdict: String
    let securityNote: String
    let securityUpdateCount: Int
    let routineUpdateCount: Int
    /// Open updates Sjel cannot apply: waiting for an upstream release or needing a manual fix.
    var waitingUpdateCount: Int = 0
    var smokeTestCommand: String = ""
    let updates: [ProjectPackageUpdate]
    let upgradeCommand: String
    let updateCheckNote: String
}

extension DeveloperProjectItem {
    /// Open updates Sjel can apply, each counted once: security fixes, then minor and major bumps.
    var updateCounts: (security: Int, minor: Int, major: Int) {
        let open = updates.filter { !$0.snoozed && $0.autoUpdatable }
        let security = open.filter { $0.kind == "security" }.count
        let major = open.filter { $0.kind != "security" && $0.risk == .breaking }.count
        return (security, open.count - security - major, major)
    }
}

struct ProjectGroupSummary: Identifiable, Equatable, Sendable {
    var id: String { name }
    let name: String
    let projectCount: Int
    let projectsWithUpdates: Int
    let securityUpdates: Int
    let routineUpdates: Int
}

struct ProjectsOverviewSnapshot: Equatable, Sendable {
    var checkedLiveUpdates: Bool = false
    var totalProjects: Int = 0
    var projectsWithUpdates: Int = 0
    var totalSecurityUpdates: Int = 0
    var totalRoutineUpdates: Int = 0
    var totalSafeUpdates: Int = 0
    /// Updates that Update All would apply (auto policy, up to "review" risk).
    var updateAllCount: Int = 0
    var groups: [ProjectGroupSummary] = []
    var projects: [DeveloperProjectItem] = []
}

/// The last scan from `sjel/security/scan.py`. The script is the one scanner;
/// this app reads its output and delegates allowlisted fixes to `security/remediate.py`.
struct SecurityScanSummary: Equatable, Sendable {
    var scanned: String = ""
    var findings: Int = 0
    var urgentFindings: Int = 0
    var kevFindings: Int = 0
    var maliciousFindings: Int = 0
    var secrets: Int = 0
    var publicRepoSecrets: Int = 0
    var supplyChainIssues: Int = 0
    var postureIssues: Int = 0
    var persistenceItems: Int = 0
    var verdictAlerts: Int = 0
    var newPersistenceItems: Int = 0
    var modifiedPersistenceItems: Int = 0
    var newExposedListeners: Int = 0
    var teamIDChanges: Int = 0
    var errors: [String] = []
    var targets: [SecurityTargetItem] = []
    var postureItems: [SecurityPostureItem] = []
    var verdicts: [String: SecurityVerdict] = [:]
    var deltaDetails = SecurityDeltaDetails()
    var digest: SecurityDigestSummary?
    /// Nil for the quick load without findings and posture rows; the filter counts need them.
    var evidence: SecurityEvidence?
    var hasEvidence: Bool { evidence != nil }

    var reportIssue: String? {
        if let first = errors.first { return first }
        guard !scanned.isEmpty, let digest else { return "Run a full scan to check this Mac." }
        return digest.coverageIssue()
    }

    var hasCompleteReport: Bool { reportIssue == nil }

    /// The targets with this name, also one that `targets.csv` does not have. Two apps in different folders can share a name.
    func targets(named name: String) -> [SecurityTargetItem] {
        let scanned = targets.filter { $0.name == name }
        guard scanned.isEmpty, let evidence else { return scanned }
        return (evidence.otherTargets + evidence.reviewedTargets).filter { $0.name == name }
    }

    enum Linked: Equatable {
        case findings([SecurityDigestItem])
        case target(SecurityTargetItem)
        /// Several items share the identifier or the name, so no action is safe.
        case ambiguous
    }

    /// What a link to the target opens: its active findings, else the target. Nil when the scan lists neither.
    func linked(to name: String) -> Linked? {
        let findings = digest?.items.filter { $0.target == name } ?? []
        if !findings.isEmpty { return findings.allSatisfy { digest?.item(id: $0.stableID) != nil } ? .findings(findings) : .ambiguous }
        let targets = targets(named: name)
        return targets.count > 1 ? .ambiguous : targets.first.map(Linked.target)
    }

    /// The Security filter whose list has the target. Nil when no list has it, or before the findings load.
    func filter(listing name: String) -> AppInventoryView.SecurityFilter? {
        if digest?.items.contains(where: { $0.target == name }) == true { return .actionNeeded }
        if evidence?.otherTargets.contains(where: { $0.name == name }) == true { return .other }
        if evidence?.reviewedTargets.contains(where: { $0.name == name }) == true { return .reviewed }
        return nil
    }

    /// Why the target needs no action now. A verdict says it itself, also when it is newer than the digest.
    func leftOutReason(_ target: SecurityTargetItem) -> String? {
        ["ok", "accept"].contains(verdicts[target.name]?.verdict) ? nil : digest?.leftOutReasons[target.name]
    }

    /// `scanned` as a date. `scan.py` writes local time without a zone.
    var scannedDate: Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.date(from: scanned)
    }

    /// "Scanned 9 hours ago", or the raw value if it does not parse. Names the oldest scope
    /// when it lags the overall time by more than an hour, as after a targeted rescan.
    var scannedLabel: String {
        guard let date = scannedDate else { return "Scanned \(scanned)" }
        let label = "Scanned \(Self.relative(date))"
        guard let digest, let oldest = digest.oldestScope else { return label }
        guard let scopeDate = oldest.date else { return label + " · \(oldest.label) never fully scanned" }
        guard date.timeIntervalSince(scopeDate) > Self.scopeLagTolerance else { return label }
        return label + " · \(oldest.label) last scanned \(Self.relative(scopeDate))"
    }

    /// A full scan stamps every scope at the same time; the overall time is written a little later.
    static let scopeLagTolerance: TimeInterval = 3600

    private static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named, unitsStyle: .wide))
    }
}

struct AppInventorySnapshot: Sendable {
    var apps: [InstalledAppItem] = []
    var brewPackages: [BrewPackageItem] = []
    var globalPackages: [GlobalPackageItem] = []
    var launchAgents: [LaunchAgentItem] = []
    var security: SecurityScanSummary?
    var brewAvailable: Bool = false
    var updatePins: [UpdatePinItem] = []
    var keepItems: [KeepItemRecord] = []
    var radarItems: [ToolingRadarItem] = []
    var feedTriageItems: [FeedTriageRadarItem] = []
    var scannedAt: Date = Date()

    /// Takes over a finished inventory scan. The findings have their own load and stay as they are.
    mutating func adoptInventory(_ inventory: AppInventorySnapshot) {
        let findings = security
        self = inventory
        security = findings
    }

    var unusedApps: [InstalledAppItem] {
        apps.filter { $0.usageStatus == .unused && !$0.kept && $0.signature != .apple }
    }

    var brewOrphans: [BrewPackageItem] {
        brewPackages.filter(\.isOrphanDependency)
    }

    var unusedBrewLeaves: [BrewPackageItem] {
        brewPackages.filter(\.isUnusedLeaf)
    }

    var deprecatedBrew: [BrewPackageItem] {
        brewPackages.filter { $0.isDeprecated && !$0.kept }
    }

    var cleanupLaunchAgents: [LaunchAgentItem] {
        launchAgents.filter { !$0.kept && ($0.targetMissing || $0.unusedAppName != nil) }
    }

    /// The formulae at their newest version. A formula that is not installed is not in it.
    var currentFormulae: Set<String> { Set(brewPackages.filter { !$0.isCask && !$0.isOutdated }.map(\.name)) }

    /// The lowercased names of the installed apps and Homebrew packages.
    var installedNames: Set<String> { Set((apps.map(\.name) + brewPackages.map(\.name)).map { $0.lowercased() }) }

    var caskOwners: CaskOwners { CaskOwners(brewPackages) }
}

/// Which cask installed the app at a path. Build it once per list.
struct CaskOwners {
    enum Owner: Equatable {
        /// Homebrew installs the cask's app at exactly this path.
        case cask(BrewPackageItem)
        /// A cask has this app, but Homebrew installs it at another path.
        case otherCopy(BrewPackageItem, path: String)
        /// A cask has this name, but Homebrew names no path for the app.
        case unclear(BrewPackageItem)
        case none

        var cask: BrewPackageItem? { if case .cask(let package) = self { package } else { nil } }

        /// Why the app has no cask uninstall, when a cask looks like its owner.
        var note: String? {
            switch self {
            case .cask, .none: nil
            case .otherCopy(let package, let path): "The cask \(package.name) installs \(path), not this copy. Uninstalling the cask would remove the other copy."
            case .unclear(let package): "Homebrew does not say where the cask \(package.name) installs its app. Sjel cannot tell if this copy belongs to it, so it offers no cask uninstall."
            }
        }
    }

    private var byPath: [String: BrewPackageItem] = [:]
    /// By lowercased name without `.app`: the bundle names and the name of the cask.
    private var byName: [String: (package: BrewPackageItem, path: String?)] = [:]

    init(_ packages: [BrewPackageItem]) {
        for package in packages where package.isCask {
            let paths = package.appPaths.map(Self.standardized)
            for path in paths {
                byPath[path] = package
                byName[Self.stem(URL(filePath: path).lastPathComponent)] = (package, path)
            }
            let names = package.appBundleNames.map(Self.stem) + [package.name.lowercased(), package.name.lowercased().replacing("-", with: " ")]
            for name in names where byName[name] == nil { byName[name] = (package, paths.first) }
        }
    }

    func owner(name: String, path: String) -> Owner {
        guard !path.isEmpty else { return .none }
        let path = Self.standardized(path)
        if let package = byPath[path] { return .cask(package) }
        guard let match = byName[Self.stem(URL(filePath: path).lastPathComponent)] ?? byName[Self.stem(name)] else { return .none }
        return match.path.map { .otherCopy(match.package, path: $0) } ?? .unclear(match.package)
    }

    private static func stem(_ name: String) -> String {
        let name = name.lowercased()
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    private static func standardized(_ path: String) -> String { (path as NSString).standardizingPath }
}
