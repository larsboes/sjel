import AppKit
import SwiftUI
import SjelKit

/// The order of loads that can overlap. An older load that finishes late must not replace newer data.
struct LoadOrder {
    private var started = 0
    private var accepted = 0

    mutating func begin() -> Int {
        started += 1
        return started
    }

    /// True when no newer load has delivered its data.
    mutating func accept(_ load: Int) -> Bool {
        guard load > accepted else { return false }
        accepted = load
        return true
    }
}

@MainActor private enum AppInventoryCache {
    static var snapshot = AppInventorySnapshot()
    static var storageReport: StorageReport?
    static var projectsOverview: ProjectsOverviewSnapshot?
    static var autopilot: AutopilotStatus?
    static var stack: TechnologyStack?
    static var starMap: StarMap?
    static var starsDate: Date?
    static var queueLoaded = false
    static var loadState = CachedLoadState()
}

struct AppInventoryView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case actionQueue = "Needs You"
        case projects = "Projects"
        case stack = "Stack"
        case apps = "Apps"
        case brew = "Global"
        case agents = "Launch Agents"
        case security = "Security"
        case cleanup = "Cleanup"
        case radar = "Radar"
        case storage = "Storage"
        var id: String { rawValue }

        /// Inventory tabs list what is installed. They sit behind one "Inventory" section.
        static let inventory: [Tab] = [.apps, .brew, .agents, .cleanup, .radar, .storage]
        var isInventory: Bool { Self.inventory.contains(self) }
        var section: TopSection {
            switch self {
            case .actionQueue: .needsYou
            case .projects: .projects
            case .stack: .stack
            case .security: .security
            default: .inventory
            }
        }
    }

    /// The top-level sections. Inventory remembers its last tab.
    enum TopSection: String, CaseIterable, Identifiable {
        case needsYou = "Needs You"
        case projects = "Projects"
        case stack = "Stack"
        case security = "Security"
        case inventory = "Inventory"
        var id: String { rawValue }
        /// The tab a section opens. Inventory has several; the window reopens the last one.
        var tab: Tab? {
            switch self {
            case .needsYou: .actionQueue
            case .projects: .projects
            case .stack: .stack
            case .security: .security
            case .inventory: nil
            }
        }
    }

    enum GlobalManagerFilter: String, CaseIterable, Identifiable {
        case homebrew = "Homebrew"
        case uv = "uv tools"
        case jsGlobal = "npm / Bun"
        case cargoGo = "Cargo / Go"
        case uvPython = "uv Python"
        case appStore = "App Store"
        case extensions = "Extensions"
        var id: String { rawValue }

        /// The managers whose packages the filter lists. Homebrew has its own list.
        var managers: [GlobalPackageManager] {
            switch self {
            case .homebrew: []
            case .uv: [.uvTool]
            case .jsGlobal: [.npmGlobal, .bunGlobal]
            case .cargoGo: [.cargo, .goBin]
            case .uvPython: [.uvPython]
            case .appStore: [.appStore]
            case .extensions: GlobalPackageManager.allCases.filter(\.isEditorExtension)
            }
        }

        var emptyText: (title: String, description: String) {
            switch self {
            case .homebrew: ("No Homebrew packages", "Homebrew formulae and casks appear here.")
            case .uv: ("No uv tools installed", "Install Python CLI tools with `uv tool install <pkg>`.")
            case .jsGlobal: ("No global npm or Bun packages", "Global npm and Bun packages appear here.")
            case .cargoGo: ("No Cargo or Go binaries", "User binaries in ~/.cargo/bin and ~/go/bin appear here.")
            case .uvPython: ("No uv-managed Pythons", "Interpreters from `uv python install` appear here. Homebrew and system Pythons are not listed.")
            case .appStore: ("No App Store apps found", "Install `mas` (`brew install mas`) to list Mac App Store apps and their updates.")
            case .extensions: ("No editor extensions", "Zed, VS Code and Cursor extensions and the main vault's Obsidian plugins appear here.")
            }
        }
    }

    enum SecurityFilter: String, CaseIterable, Identifiable {
        case actionNeeded = "Action Needed"
        case other = "Other Findings"
        case reviewed = "Reviewed & Clean"
        case posture = "Mac Posture"
        var id: String { rawValue }

        /// What the pill's number counts. Target rows and posture checks are not Needs You decisions.
        func countHelp(_ count: Int) -> String {
            switch self {
            case .actionNeeded: "\(sjelCount(count, "item")) from the scan digest, the same as in Needs You."
            case .other: "\(sjelCount(count, "target")) with findings that need no action now."
            case .reviewed: "\(sjelCount(count, "target")) with a verdict or no findings."
            case .posture: "\(sjelCount(count, "item")) to look at."
            }
        }
    }

    @Binding var tab: Tab
    var updater: AppUpdateChecker? = nil
    @State var snapshot = AppInventoryCache.snapshot
    @State var storageReport: StorageReport? = AppInventoryCache.storageReport
    @State var storageLoading = false
    @State var storageMode: StorageMode = .map
    @State var storageMap = StorageMapState()
    @State var storageCleanup = StorageCleanupModel.shared
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var loading = false
    @State var search = ""
    @State var copiedBrewUpgrade = false
    @State var copiedCommand: String?
    /// The agent that `security/review` starts. Picking one from a menu makes it the default.
    @AppStorage("securityAgent") var securityAgentRaw = SecurityAgent.pi.rawValue
    @State var securityFilter: SecurityFilter = .actionNeeded
    @State private var securityLoads = LoadOrder()
    @State private var autopilotLoads = LoadOrder()
    /// From the first full load on, every load reads the findings. A quick one would remove them.
    @State private var needsFindings = false
    /// The project or target route whose row the list showed.
    @State var seenRoute: SjelRoute?
    /// What the inspector shows for an item without a route.
    @State var inspected: InspectedItem?
    @State var securityScanning = false
    @State var securityError: String?
    @State var remediationBanner: String?
    @State var pendingRemediation: SecurityRemediationAction?
    @State var verdictTarget: SecurityTargetItem?
    /// The item whose answer is on its way.
    @State var answering: String?
    @State var showingRemediationHistory = false
    @State var driftExpanded = false
    @State var selectedBrewPackages: Set<String> = []
    @State var driftScheduleInstalled = false
    @State var projectsOverview: ProjectsOverviewSnapshot? = AppInventoryCache.projectsOverview
    @State var autopilot: AutopilotStatus? = AppInventoryCache.autopilot
    @State var autopilotRunning = false
    @State private var isWindowVisible = true
    /// The run's current step. Also set while a scheduled run started by launchd is in progress.
    @State var autopilotProgress: AutopilotProgress?
    @State var autopilotClickedAt: Date?
    @State var projectsLoading = false
    @State private var queuedProjectRefresh: Bool?
    @State var stack: TechnologyStack? = AppInventoryCache.stack
    @State var stackMode: StackMode = .list
    @State var stackLoading = false
    @State var stackError: String?
    @State var starMap: StarMap? = AppInventoryCache.starMap
    @State var starsDate: Date? = AppInventoryCache.starsDate
    @State var starsLoading = false
    @State var starsError: String?
    @State var starFilter: StarFilter = .all
    @State var selectedProjectGroup: String = "All"
    @State var projectsOnlyWithUpdates = false
    @State var selectedProjectPackages: [String: Set<String>] = [:]
    @State var showSnoozedUpdates = false
    /// Keys (`project:package:version`) of fixes being prepared, landed or discarded right now.
    @State var preparing: Set<String> = []
    @State var showHandled = false
    @State var showWaitingUpstream = false
    @State var showReportOnly = false
    @State var autopilotExpanded = false
    @State var showAllEvents = false
    @State var queueLoaded = AppInventoryCache.queueLoaded
    @State private var loadState = AppInventoryCache.loadState
    /// The step the walk-through shows; nil lists every decision.
    @State var walkIndex: Int?
    /// The grouped verdict entries that are open.
    @State var expandedLapses: Set<NeedsYouRow.LapseReason> = []
    @Environment(SjelNavigator.self) var navigator
    @State var projectPreview: ProjectsOverviewSnapshot?
    private var needsInventory: Bool { tab.isInventory || tab == .security || showHandled }
    @State private var queuedScan: (scope: SecurityScanScope, targets: [String])?
    @State var radarSheetPrefill: AddRadarItemSheet.Prefill?
    @State var radarStatusFilter: String = "All"
    @State var radarAuditInput: String = ""
    @State var globalManagerFilter: GlobalManagerFilter = .homebrew
    /// Lets filter pills morph their Liquid Glass between selections.
    @Namespace var pillGlass
    #if DEBUG
    /// Draws `snapshotPage` with data it already holds, and runs no loader.
    var isSnapshot = false
    #endif

    var body: some View {
        #if DEBUG
        if isSnapshot { snapshotPage.buttonStyle(.glass) } else { page }
        #else
        page
        #endif
    }

    private var page: some View {
        contentView
        .safeAreaBar(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                // Detail routes (a package, a project, a technology, a target, a decision) live here, so the path to them does too.
                if navigator.current.isDetail {
                    SjelBreadcrumbBar(trail: navigator.current.trail, title: breadcrumbTitle) { navigator.open($0) }
                }
                headerBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sjelPageZoom()
        .inspector(isPresented: inspectorShown) { inspectorContent }
        // The default for the header, the list and the inspector.
        .buttonStyle(.glass)
        .task {
            await reloadQueue()
            driftScheduleInstalled = await SecurityRemediationRunner.driftScheduleInstalled()
        }
        .onDisappear {
            AppInventoryCache.snapshot = snapshot
            AppInventoryCache.storageReport = storageReport
            AppInventoryCache.projectsOverview = projectsOverview
            AppInventoryCache.autopilot = autopilot
            AppInventoryCache.stack = stack
            AppInventoryCache.starMap = starMap
            AppInventoryCache.starsDate = starsDate
            AppInventoryCache.queueLoaded = queueLoaded
            AppInventoryCache.loadState = loadState
        }
        .onChange(of: inspected.map(isHidden) ?? false) { _, hidden in
            if hidden { inspected = nil }
        }
        .onChange(of: RouteRow(route: navigator.current, visibility: visibility(of: navigator.current)), initial: true) { _, row in
            follow(row)
        }
        .task(id: tab) {
            if tab == .security, snapshot.security?.hasEvidence != true { await loadFindings() }
            if tab == .stack { await loadStack() }
        }
        .task(id: usesStarData) {
            if usesStarData { await loadStars() }
        }
        .task(id: needsInventory) {
            if needsInventory { await refresh() }
        }
        // Poll fast during a run this view started, slowly otherwise to notice a scheduled run.
        .task(id: "\(autopilotRunning)-\(isWindowVisible)") {
            guard isWindowVisible || autopilotRunning else { return }
            while !Task.isCancelled {
                let progress = await Task.detached(priority: .utility) { AutopilotProgress.load() }.value
                let scheduledRunEnded = autopilotProgress != nil && progress == nil && !autopilotRunning
                if progress != autopilotProgress {
                    withAnimation(.smooth) { autopilotProgress = progress }
                }
                if scheduledRunEnded { await reloadQueue() }
                try? await Task.sleep(for: .seconds(autopilotRunning || progress != nil ? 1 : 45))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in
            isWindowVisible = NSApp.windows.contains { $0.canBecomeMain && $0.occlusionState.contains(.visible) }
        }
        .sheet(item: $pendingRemediation) { action in
            SecurityRemediationPreviewSheet(action: action) { message, followUpScope in
                remediationBanner = message
                let followUpTargets = action.followUpScanTargets
                switch action {
                case .driftSchedule:
                    Task { driftScheduleInstalled = await SecurityRemediationRunner.driftScheduleInstalled() }
                case .brewUpgrade, .brewUninstall, .brewAutoremove, .brewInstall, .uvToolUpgrade, .uvToolUninstall, .uvPythonUninstall, .npmGlobalAction, .bunGlobalAction, .trashApp, .trashLaunchAgent:
                    selectedBrewPackages.removeAll()
                    runSecurityScan(scope: followUpScope)
                    Task { await refresh() }
                case .projectUpdate(let path, _, _, _), .cleanProjectCaches(let path, _):
                    // The updated folder can be a part of the selected project.
                    selectedProjectPackages = selectedProjectPackages.filter { path != $0.key && !path.hasPrefix($0.key + "/") }
                    runSecurityScan(scope: followUpScope, targets: followUpTargets)
                    Task { await loadProjects(checkUpdates: projectsOverview?.checkedLiveUpdates ?? false) }
                case .updateAll(_, _, _, let brew, _):
                    if !brew.isEmpty { selectedBrewPackages.removeAll() }
                    selectedProjectPackages.removeAll()
                    runSecurityScan(scope: followUpScope, targets: followUpTargets)
                    Task {
                        if !brew.isEmpty { await refresh() }
                        await loadProjects(checkUpdates: projectsOverview?.checkedLiveUpdates ?? false)
                    }
                default:
                    runSecurityScan(scope: followUpScope)
                }
            }
        }
        .sheet(item: $radarSheetPrefill) { prefill in
            AddRadarItemSheet(prefill: prefill) { message in
                remediationBanner = message
                Task.detached(priority: .utility) {
                    let loaded = AppInventoryScanner.loadToolingRadar()
                    await MainActor.run { snapshot.radarItems = loaded }
                }
                if usesStarData { Task { await loadStars(refresh: true) } }
            }
        }
        .sheet(item: $verdictTarget) { target in
            SecurityVerdictSheet(
                targetName: target.name,
                existing: snapshot.security?.verdicts[target.name]
            ) { message in
                remediationBanner = message
                Task { await loadFindings() }
            }
        }
        .sheet(isPresented: $showingRemediationHistory) {
            SecurityRemediationHistorySheet { message in
                remediationBanner = message
                runSecurityScan(scope: .posture)
            }
        }
    }

    private var headerBar: some View {
        // The tab menu and the inspector together leave little width.
        let isCompact = tab.isInventory && inspectorShown.wrappedValue
        return HStack(spacing: 12) {
            if tab.isInventory {
                Picker("Inventory", selection: $tab) {
                    ForEach(Tab.inventory) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            Spacer()

            if tab != .actionQueue {
                SjelFilterField(prompt: "Filter…", text: $search, maxWidth: 190, minWidth: isCompact ? 60 : 90,
                                identifier: "sjel.apps.filterField")
            }

            Button {
                Task {
                    if needsInventory { await refresh() }
                    if tab == .stack { if usesStarData { await loadStars(refresh: true) } else { await loadStack() } }
                    await reloadQueue()
                    loadState.markLoaded()
                    AppInventoryCache.loadState = loadState
                }
            } label: {
                let label = Label(loading ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
                if isCompact { label.labelStyle(.iconOnly) } else { label }
            }
            .keyboardShortcut("r", modifiers: .command)
            .help(loadState.refreshHelp("Refresh"))
            .fixedSize()
            .disabled(loading || projectsLoading || stackLoading || starsLoading || securityScanning || autopilotRunning)
            .accessibilityIdentifier("sjel.apps.refreshButton")
        }
        .padding(SjelSpacing.l)
    }

    @ViewBuilder
    private var contentView: some View {
        if tab == .actionQueue {
            actionQueueView
        } else if showsStarMap || showsStorageMap {
            // A map fills the page instead of scrolling with it.
            VStack(alignment: .leading, spacing: SjelSpacing.m) {
                tabHeader
                sectionList { tabContent }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            sectionPage(tabHeader) { tabContent }
        }
    }

    /// The fixed part of a tab. Needs You has none.
    @ViewBuilder
    private var tabHeader: some View {
        switch tab {
        case .actionQueue: EmptyView()
        case .projects: projectsHeader
        case .stack: stackHeader
        case .apps: appsHeader
        case .brew: globalHeader
        case .agents: agentsHeader
        case .security: securityHeader
        case .cleanup: cleanupHeader
        case .radar: radarHeader
        case .storage: storageHeader
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .actionQueue: actionQueueContent
        case .projects: projectsContent
        case .stack: stackContent
        case .apps: appsContent
        case .brew: globalContent
        case .agents: agentsContent
        case .security: securityContent
        case .cleanup: cleanupContent
        case .radar: radarContent
        case .storage: storageContent
        }
    }

    func badge(_ text: String, _ color: Color) -> some View {
        SjelStatusPill(text: text, tint: color)
    }

    func riskBadge(_ risk: UpdateRiskLevel) -> some View { badge(riskLabel(risk), riskColor(risk)) }

    func riskLabel(_ risk: UpdateRiskLevel) -> String { risk.rawValue.capitalized }

    func riskColor(_ risk: UpdateRiskLevel) -> Color {
        switch risk {
        case .safe: .green
        case .review: .orange
        case .breaking: .red
        }
    }

    var pendingProjectPaths: [String] {
        (projectsOverview?.projects ?? [])
            .filter { proj in proj.updates.contains { !$0.snoozed && $0.autoUpdatable } }
            .map(\.path)
    }

    func snoozeUpdate(scope: String, target: String = "", package: String, version: String, reloadBrew: Bool = false) {
        Task {
            do {
                let msg = try await SecurityRemediationRunner.snoozeUpdate(
                    scope: scope,
                    target: target,
                    package: package,
                    version: version
                )
                remediationBanner = msg
                if reloadBrew {
                    await refresh()
                } else {
                    snapshot.updatePins = AppInventoryScanner.loadUpdatePins()
                    await loadProjects(checkUpdates: projectsOverview?.checkedLiveUpdates ?? false)
                }
            } catch {
                securityError = error.localizedDescription
            }
        }
    }

    func unsnoozeUpdate(id: String, reloadBrew: Bool = false) {
        Task {
            do {
                let msg = try await SecurityRemediationRunner.unsnoozeUpdate(id: id)
                remediationBanner = msg
                if reloadBrew {
                    await refresh()
                } else {
                    snapshot.updatePins = AppInventoryScanner.loadUpdatePins()
                    await loadProjects(checkUpdates: projectsOverview?.checkedLiveUpdates ?? false)
                }
            } catch {
                securityError = error.localizedDescription
            }
        }
    }

    private func reloadQueue() async {
        // Keep the findings of an earlier load up to date. Without them the quick load is enough for Needs You.
        let includeEvidence = needsFindings
        let securityLoad = securityLoads.begin(), autopilotLoad = autopilotLoads.begin()
        let saved = await Task.detached(priority: .utility) {
            let scan = AppInventoryScanner.loadSecurityScan(includeEvidence: includeEvidence)
            let preview = scan.flatMap { SecurityDecisions.loadProjectPreview(scan: $0) }
            return (scan, AppInventoryScanner.loadAutopilot(), preview)
        }.value
        guard !Task.isCancelled else { return }
        if securityLoads.accept(securityLoad) { snapshot.security = saved.0 }
        if autopilotLoads.accept(autopilotLoad) { autopilot = saved.1 }
        snapshot.updatePins = AppInventoryScanner.loadUpdatePins()
        if !queueLoaded { projectPreview = saved.2 }
        await loadProjects(checkUpdates: projectsOverview?.checkedLiveUpdates ?? false)
        projectPreview = nil
        queueLoaded = true
    }

    func loadProjects(checkUpdates: Bool) async {
        if projectsLoading {
            queuedProjectRefresh = checkUpdates || queuedProjectRefresh == true
            return
        }
        projectsLoading = true
        var live = checkUpdates
        repeat {
            queuedProjectRefresh = nil
            let loaded = await AppInventoryScanner.loadProjectsOverview(checkUpdates: live)
            if !Task.isCancelled { projectsOverview = loaded }
            live = queuedProjectRefresh ?? false
        } while queuedProjectRefresh != nil && !Task.isCancelled
        projectsLoading = false
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        snapshot.adoptInventory(await AppInventoryScanner.scanSystem())
        loading = false
    }

    /// Gives one of the answers that the item offers, then shows the new list.
    func give(_ answer: SecurityDigestItem.Answer, to item: SecurityDigestItem) {
        guard answering == nil else { return }
        answering = item.stableID
        securityError = nil
        Task {
            do { remediationBanner = try await SecurityRemediationRunner.answer(answer, to: item) } catch { securityError = error.localizedDescription }
            await loadFindings()
            answering = nil
        }
    }

    /// Loads the last scan with its findings, without the installed software.
    func loadFindings() async {
        needsFindings = true
        let load = securityLoads.begin()
        let loaded = await Task.detached(priority: .userInitiated) { AppInventoryScanner.loadSecurityScan() }.value
        if !Task.isCancelled, securityLoads.accept(load) { snapshot.security = loaded }
    }

    func reloadAutopilot() async {
        let load = autopilotLoads.begin()
        let loaded = await Task.detached(priority: .utility) { AppInventoryScanner.loadAutopilot() }.value
        if autopilotLoads.accept(load) { autopilot = loaded }
    }

    static let policyHelp = [
        "watch": "Sjel never changes this project. The autopilot notifies you about new advisories, fixes, Dependabot alerts, and upstream dependency changes.",
        "upstream": "Fork: Sjel never changes it. The autopilot notifies you about new upstream commits.",
        "ignore": "No update checks.",
    ]

    func runAutopilot(_ arguments: [String]) {
        autopilotRunning = arguments.first == "run"
        if autopilotRunning { autopilotClickedAt = .now }
        Task {
            if let error = await AppInventoryScanner.runAutopilot(arguments) {
                securityError = error
                autopilotRunning = false
                return
            }
            await reloadAutopilot()
            if arguments.first == "undo", let index = arguments.firstIndex(of: "--repo"), index + 1 < arguments.count {
                runSecurityScan(scope: .repos, targets: [arguments[index + 1]])
            } else if autopilotRunning {
                await loadFindings()
                await loadProjects(checkUpdates: projectsOverview?.checkedLiveUpdates ?? false)
                autopilotRunning = false
            }
        }
    }

    /// Runs one scan at a time. A request during a scan waits and merges with other waiting
    /// requests, so parallel scans never compete for the CPU or overwrite each other's output.
    func runSecurityScan(scope: SecurityScanScope = .full, targets: [String] = []) {
        if securityScanning {
            queuedScan = Self.mergeScans(queuedScan, (scope, targets))
            return
        }
        securityScanning = true
        securityError = nil
        Task {
            securityError = await AppInventoryScanner.runSecurityScan(scope: scope, targets: targets)
            await loadFindings()
            await loadProjects(checkUpdates: projectsOverview?.checkedLiveUpdates ?? false)
            securityScanning = false
            // The technology list counts the findings of the last scan.
            if stack != nil { await loadStack() }
            if let next = queuedScan {
                queuedScan = nil
                runSecurityScan(scope: next.scope, targets: next.targets)
            }
        }
    }

    static func mergeScans(
        _ a: (scope: SecurityScanScope, targets: [String])?,
        _ b: (scope: SecurityScanScope, targets: [String])
    ) -> (scope: SecurityScanScope, targets: [String]) {
        guard let a else { return b }
        guard a.scope == b.scope else { return (.full, []) }
        // An empty target list means the whole scope.
        if a.targets.isEmpty || b.targets.isEmpty { return (a.scope, []) }
        return (a.scope, Array(Set(a.targets + b.targets)).sorted())
    }

    func openInRex(_ command: [String]) {
        do { try RexPane.open(command) }
        catch { securityError = error.localizedDescription }
    }

    var securityAgent: SecurityAgent { SecurityAgent(rawValue: securityAgentRaw) ?? .pi }

    /// Starts `security/review` with an agent. A given agent becomes the new default.
    func runSecurityAgent(_ mode: [String], agent: SecurityAgent? = nil) {
        if let agent { securityAgentRaw = agent.rawValue }
        openInRex(["security/review", "--agent", (agent ?? securityAgent).rawValue] + mode)
    }

    /// A split button: a click runs the default agent, the menu runs another and makes it the default.
    @ViewBuilder
    func agentButton(_ verb: String, mode: [String], prominent: Bool = false, help: String) -> some View {
        if prominent {
            agentMenu(verb, mode: mode, help: help).buttonStyle(.glassProminent)
        } else {
            agentMenu(verb, mode: mode, help: help).buttonStyle(.glass)
        }
    }

    private func agentMenu(_ verb: String, mode: [String], help: String) -> some View {
        Menu {
            ForEach(SecurityAgent.allCases) { agent in
                Button {
                    runSecurityAgent(mode, agent: agent)
                } label: {
                    if agent == securityAgent {
                        Label("\(verb) with \(agent.label)", systemImage: "checkmark")
                    } else {
                        Text("\(verb) with \(agent.label)")
                    }
                }
            }
        } label: {
            Text("\(verb) with \(securityAgent.label)")
        } primaryAction: {
            runSecurityAgent(mode)
        }
        .menuStyle(.button)
        .fixedSize()
        .help(help)
        .accessibilityHint("Opens a Rex pane. The menu picks another agent.")
    }

    func openDashboard() {
        var components = URLComponents(string: "obsidian://open")!
        components.queryItems = [
            URLQueryItem(name: "vault", value: SjelPaths.vault.lastPathComponent),
            URLQueryItem(name: "file", value: "\(AppInventoryScanner.securityRelativePath)/\(AppInventoryScanner.securityDashboard.deletingPathExtension().lastPathComponent)"),
        ]
        if let url = components.url { NSWorkspace.shared.open(url) }
    }
}

/// Agents that `security/review --agent` can start.
enum SecurityAgent: String, CaseIterable, Identifiable {
    case pi
    case claude
    case agy

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pi: "pi"
        case .claude: "Claude Code"
        case .agy: "agy"
        }
    }
}

#if DEBUG
/// Synthetic data for snapshot tests. The app never uses it.
struct AppInventoryFixture {
    var security: SecurityScanSummary?
    /// The installed software. `security` replaces its scan.
    var inventory = AppInventorySnapshot()
    var storage: StorageReport?
    var storageMode: AppInventoryView.StorageMode = .map
    var storageMap = StorageMapState()
    var storageCleanup: StorageCleanupModel?
    var manager: AppInventoryView.GlobalManagerFilter = .homebrew
    var projects: ProjectsOverviewSnapshot?
    var autopilot: AutopilotStatus?
    var filter: AppInventoryView.SecurityFilter = .actionNeeded
    var inspected: InspectedItem?
    var autopilotExpanded = false
    var search = ""
    var stack: TechnologyStack?
    var stackMode: AppInventoryView.StackMode = .list
    var starMap: StarMap?
    var starFilter: StarFilter = .all
}

extension AppInventoryView {
    init(tab: Tab, fixture: AppInventoryFixture) {
        self.init(tab: .constant(tab), isSnapshot: true)
        var snapshot = fixture.inventory
        snapshot.security = fixture.security
        _snapshot = State(initialValue: snapshot)
        _storageReport = State(initialValue: fixture.storage)
        _storageMode = State(initialValue: fixture.storageMode)
        _storageMap = State(initialValue: fixture.storageMap)
        _storageCleanup = State(initialValue: fixture.storageCleanup ?? StorageCleanupModel())
        _globalManagerFilter = State(initialValue: fixture.manager)
        _projectsOverview = State(initialValue: fixture.projects)
        _autopilot = State(initialValue: fixture.autopilot)
        _securityFilter = State(initialValue: fixture.filter)
        _inspected = State(initialValue: fixture.inspected)
        _autopilotExpanded = State(initialValue: fixture.autopilotExpanded)
        _search = State(initialValue: fixture.search)
        _stack = State(initialValue: fixture.stack)
        _stackMode = State(initialValue: fixture.stackMode)
        _starMap = State(initialValue: fixture.starMap)
        _starFilter = State(initialValue: fixture.starFilter)
        _queueLoaded = State(initialValue: true)
    }

    /// The page and its inspector without scroll views and the system's inspector column, which an offscreen window does not draw.
    fileprivate var snapshotPage: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: SjelSpacing.m) {
                headerBar
                if tab == .actionQueue {
                    actionQueueContent
                } else {
                    tabHeader
                    sectionList { tabContent }
                }
            }
            if inspectorShown.wrappedValue {
                Divider()
                inspectorItem.padding(SjelSpacing.l).frame(width: 320, alignment: .leading)
            }
        }
    }
}
#endif
