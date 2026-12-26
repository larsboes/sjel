import AppKit
import SjelKit
import SwiftUI

/// The Apps, Global and Launch Agents tabs: one line per installed item. The inspector holds the actions.
extension AppInventoryView {
    // MARK: - Apps

    var shownApps: [InstalledAppItem] { snapshot.apps.filter { matchesSearch($0.name, $0.bundleID) } }

    var appsHeader: some View {
        sectionHeader("Installed Apps", detail: "\(sjelCount(snapshot.apps.count, "app")) · \(snapshot.unusedApps.count) unused") {}
    }

    @ViewBuilder
    var appsContent: some View {
        actionNotices
        let apps = shownApps, marked = markedItem, owners = snapshot.caskOwners
        if loading && snapshot.apps.isEmpty {
            loadingInventory
        } else if !apps.isEmpty {
            rowCard { ForEach(apps) { appRow($0, marked: marked, owners: owners) } }
        } else if search.isEmpty {
            emptyList("No apps found", "app.dashed", "Refresh to read the Applications folders again.")
        } else {
            noSearchMatches
        }
    }

    var loadingInventory: some View { loadingList("Scanning installed apps, Homebrew packages, and launch agents…") }

    private func appRow(_ app: InstalledAppItem, marked: InspectedItem?, owners: CaskOwners) -> some View {
        let update = outdatedCask(app, owners)
        let icon: (name: String, tint: Color) = update.map { ("arrow.up.circle", riskColor($0.risk)) }
            ?? (app.signature == .unsigned ? ("exclamationmark.shield", .red) : ("app", .secondary))
        let detail = [
            app.kept ? "Kept" : app.usageStatus.rawValue,
            app.isDuplicateInstall ? "duplicate" : nil,
            app.lastUsedDate.map { "opened \($0.formatted(.relative(presentation: .named)))" } ?? "never opened",
            app.signature.rawValue,
        ].compactMap { $0 }.joined(separator: " · ")
        return inspectorRow(app.name, detail: detail, systemImage: icon.name, tint: icon.tint, isSelected: marked == .app(app.id)) {
            inspect(.app(app.id))
        } trailing: {
            versionText(app.version, latest: update?.latestVersion)
        }
    }

    private func outdatedCask(_ app: InstalledAppItem, _ owners: CaskOwners) -> BrewPackageItem? {
        owners.owner(name: app.name, path: app.path).cask.flatMap { $0.isOutdated ? $0 : nil }
    }

    func appInspector(_ app: InstalledAppItem) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.l) {
            appSummary(app)
            if let cask = outdatedCask(app, snapshot.caskOwners) {
                inspectorSection("Update") {
                    if let latest = cask.latestVersion { SjelRangePill(from: app.version, to: latest, accent: riskColor(cask.risk)) }
                    riskBadge(cask.risk)
                    ForEach(cask.impactReasons, id: \.self) { Text($0).foregroundStyle(SjelText.secondary) }
                }
                inspectorActions {
                    Button("Upgrade Cask…") { pendingRemediation = .brewUpgrade(packages: [cask.name], impactNotes: cask.impactReasons) }
                }
            } else if app.usageStatus == .unused && !app.kept && app.signature != .apple {
                removeAppActions(app)
            }
        }
    }

    /// The title, the state and the facts of an app.
    @ViewBuilder
    func appSummary(_ app: InstalledAppItem) -> some View {
        inspectorTitle(app.name)
        FinanceFlow(spacing: 6) {
            if app.kept { badge("Kept", .blue) } else { badge(app.usageStatus.rawValue, usageColor(app.usageStatus)) }
            if app.isDuplicateInstall { badge("duplicate", .orange) }
            badge(app.signature.rawValue, signatureColor(app.signature))
        }
        inspectorFacts([
            ("Version", app.version),
            ("Last opened", app.lastUsedDate?.formatted(.relative(presentation: .named)) ?? "Never"),
            ("Bundle ID", app.bundleID),
            ("Path", app.path),
        ])
    }

    /// Keep, or remove this copy of the app.
    @ViewBuilder
    func removeAppActions(_ app: InstalledAppItem) -> some View {
        let owner = snapshot.caskOwners.owner(name: app.name, path: app.path)
        inspectorActions {
            Button("Keep") { markKeep(scope: "app", name: app.name, keep: true) }
            Button(owner.cask != nil ? "Uninstall Cask…" : "Move to Trash…") { pendingRemediation = Self.removal(of: app, owner: owner) }
        }
        if let note = owner.note { Text(note).foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true) }
    }

    /// The cask only when it installed this path. The Trash gets exactly this path.
    static func removal(of app: InstalledAppItem, owner: CaskOwners.Owner) -> SecurityRemediationAction {
        owner.cask.map { .brewUninstall(packages: [$0.name], isCask: true) } ?? .trashApp(name: app.name, path: app.path)
    }

    private func usageColor(_ status: AppUsageStatus) -> Color {
        switch status {
        case .active: .green
        case .rare: .orange
        case .unused: .purple
        }
    }

    private func signatureColor(_ signature: InstalledAppItem.SignatureKind) -> Color {
        switch signature {
        case .apple, .developerID: .green
        case .development: .blue
        case .adHoc: .orange
        case .unsigned: .red
        }
    }

    // MARK: - Global

    var shownBrewPackages: [BrewPackageItem] {
        guard globalManagerFilter == .homebrew else { return [] }
        return snapshot.brewPackages.filter { matchesSearch($0.name) && (showSnoozedUpdates || !$0.snoozed) }
    }

    var shownGlobalPackages: [GlobalPackageItem] {
        packages(of: globalManagerFilter).filter { matchesSearch($0.name, $0.detail) }
    }

    private func packages(of filter: GlobalManagerFilter) -> [GlobalPackageItem] {
        snapshot.globalPackages.filter { filter.managers.contains($0.manager) }
    }

    private var activeOutdatedBrew: [BrewPackageItem] { snapshot.brewPackages.filter { $0.isOutdated && !$0.snoozed } }

    var globalHeader: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            sectionHeader("Global Packages", detail: globalSummary) { globalControls }
            chipRow {
                ForEach(GlobalManagerFilter.allCases) { filter in
                    let count = filter == .homebrew ? snapshot.brewPackages.count : packages(of: filter).count
                    SjelChip(filter.rawValue, count: "\(count)", isSelected: globalManagerFilter == filter) { globalManagerFilter = filter }
                        .glassEffectID("global.\(filter.rawValue)", in: pillGlass)
                }
            }
        }
    }

    private var globalSummary: String {
        guard globalManagerFilter == .homebrew else {
            let items = packages(of: globalManagerFilter), outdated = items.count(where: \.isOutdated)
            return sjelCount(items.count, "package") + (outdated > 0 ? " · \(outdated) outdated" : "")
        }
        let outdated = activeOutdatedBrew, safe = outdated.count { $0.risk == .safe }
        return sjelCount(outdated.count, "outdated Homebrew package") + (safe > 0 ? " · \(safe) safe" : "")
    }

    @ViewBuilder
    private var globalControls: some View {
        switch globalManagerFilter {
        case .homebrew: homebrewControls
        case .uv where !packages(of: .uv).isEmpty:
            Button("Upgrade All uv Tools…") { pendingRemediation = .uvToolUpgrade(tool: nil) }.buttonStyle(.glassProminent)
        case .appStore where packages(of: .appStore).contains(where: \.isOutdated):
            Button("Open App Store Updates") {
                if let url = URL(string: "macappstore://showUpdatesPage") { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.glassProminent)
        default: EmptyView()
        }
    }

    @ViewBuilder
    private var homebrewControls: some View {
        let outdated = activeOutdatedBrew
        let safe = outdated.filter { $0.risk == .safe }
        let snoozed = snapshot.brewPackages.count { $0.isOutdated && $0.snoozed }
        if snoozed > 0 {
            Toggle("Show snoozed (\(snoozed))", isOn: $showSnoozedUpdates).toggleStyle(.checkbox).font(.callout).fixedSize()
        }
        if !outdated.isEmpty {
            Button(copiedBrewUpgrade ? "Copied ✓" : "Copy `brew upgrade`") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("brew upgrade \(outdated.map(\.name).joined(separator: " "))", forType: .string)
                copiedBrewUpgrade = true
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    copiedBrewUpgrade = false
                }
            }
            .fixedSize()
            if !safe.isEmpty && selectedBrewPackages.isEmpty && safe.count < outdated.count {
                Button("Upgrade Safe (\(safe.count))…") { pendingRemediation = .brewUpgrade(packages: safe.map(\.name)) }.fixedSize()
            }
            let chosen = selectedBrewPackages.isEmpty ? outdated : outdated.filter { selectedBrewPackages.contains($0.name) }
            Button(selectedBrewPackages.isEmpty ? "Upgrade All…" : "Upgrade Selected (\(chosen.count))…") {
                pendingRemediation = .brewUpgrade(
                    packages: chosen.map(\.name).sorted(),
                    impactNotes: chosen.flatMap { package in package.risk == .safe ? [] : package.impactReasons.map { "\(package.name): \($0)" } }
                )
            }
            .buttonStyle(.glassProminent)
            .disabled(chosen.isEmpty)
            .fixedSize()
        }
    }

    @ViewBuilder
    var globalContent: some View {
        actionNotices
        let brew = shownBrewPackages, others = shownGlobalPackages, marked = markedItem
        if loading && snapshot.apps.isEmpty {
            loadingInventory
        } else if !brew.isEmpty {
            let selectable = brew.contains { $0.isOutdated && !$0.snoozed }
            rowCard { ForEach(brew) { brewRow($0, selectable: selectable, marked: marked) } }
        } else if !others.isEmpty {
            rowCard { ForEach(others) { globalPackageRow($0, marked: marked) } }
        } else if search.isEmpty {
            let empty = globalManagerFilter.emptyText
            emptyList(empty.title, "shippingbox", empty.description)
        } else {
            noSearchMatches
        }
    }

    /// The checkbox selects the package for Upgrade Selected, so it stays outside the inspector.
    private func brewRow(_ package: BrewPackageItem, selectable: Bool, marked: InspectedItem?) -> some View {
        let isOutdated = package.isOutdated && !package.snoozed
        let icon: (name: String, tint: Color) = isOutdated ? ("arrow.up.circle", riskColor(package.risk))
            : (package.isDeprecated ? ("exclamationmark.triangle", .red) : (package.isCask ? "macwindow" : "terminal", .secondary))
        let states = brewStates(package).map(\.text) + (package.isOutdated ? [riskLabel(package.risk)] + package.impactReasons : [])
        return HStack(spacing: SjelSpacing.m) {
            if selectable {
                Toggle("Select \(package.name)", isOn: Binding {
                    selectedBrewPackages.contains(package.name)
                } set: { checked in
                    if checked { selectedBrewPackages.insert(package.name) } else { selectedBrewPackages.remove(package.name) }
                })
                .labelsHidden()
                .toggleStyle(.checkbox)
                .opacity(isOutdated ? 1 : 0)
                .disabled(!isOutdated)
                .accessibilityHidden(!isOutdated)
            }
            inspectorRow(package.name, detail: ([package.isCask ? "cask" : "formula"] + states).joined(separator: " · "),
                         systemImage: icon.name, tint: icon.tint, isSelected: marked == .brew(package.id)) {
                inspect(.brew(package.id))
            } trailing: {
                versionText(package.installedVersion, latest: package.latestVersion)
            }
        }
    }

    private func brewStates(_ package: BrewPackageItem) -> [(text: String, tint: Color)] {
        [
            package.isRunningApp ? ("running", .orange) : nil,
            package.snoozed ? ("snoozed", .secondary) : nil,
            package.isDeprecated ? ("deprecated", .red) : nil,
            package.isOrphanDependency ? ("orphan", .purple) : (package.isUnusedLeaf ? ("unused CLI", .secondary) : nil),
        ].compactMap { $0 }
    }

    func brewInspector(_ package: BrewPackageItem) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.l) {
            brewSummary(package)
            if let latest = package.latestVersion {
                inspectorSection("Update") {
                    SjelRangePill(from: package.installedVersion, to: latest, accent: riskColor(package.risk))
                    if package.isOutdated {
                        riskBadge(package.risk)
                        ForEach(package.impactReasons, id: \.self) { Text($0).foregroundStyle(SjelText.secondary) }
                    }
                }
                inspectorActions {
                    if !package.snoozed {
                        Button("Snooze \(latest)") { snoozeUpdate(scope: "brew", package: package.name, version: latest, reloadBrew: true) }
                    } else if let pin = UpdatePinItem.active(in: snapshot.updatePins, scope: "brew", package: package.name, version: latest) {
                        Button("Unsnooze") { unsnoozeUpdate(id: pin.id, reloadBrew: true) }
                    }
                }
            }
        }
    }

    /// The title, the state and the facts of a Homebrew package.
    @ViewBuilder
    func brewSummary(_ package: BrewPackageItem) -> some View {
        inspectorTitle(package.name)
        FinanceFlow(spacing: 6) {
            badge(package.isCask ? "cask" : "formula", .secondary)
            ForEach(brewStates(package), id: \.text) { badge($0.text, $0.tint) }
        }
        inspectorFacts([("Version", package.installedVersion), ("Used by", package.usedBy.joined(separator: ", "))])
        if let homepage = package.homepage, let url = URL(string: homepage) {
            Link(homepage, destination: url).buttonStyle(.sjelLink).lineLimit(1)
        }
    }

    private func globalPackageRow(_ item: GlobalPackageItem, marked: InspectedItem?) -> some View {
        inspectorRow(item.name, detail: "\(item.manager.rawValue) · \(item.detail)", systemImage: item.isOutdated ? "arrow.up.circle" : "shippingbox",
                     tint: item.isOutdated ? .orange : .secondary, isSelected: marked == .global(item.id)) {
            inspect(.global(item.id))
        } trailing: {
            versionText(item.installedVersion, latest: item.isOutdated ? item.latestVersion : nil)
        }
    }

    func globalPackageInspector(_ item: GlobalPackageItem) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.l) {
            inspectorTitle(item.name)
            badge(item.manager.rawValue, .secondary)
            if item.isOutdated, let latest = item.latestVersion {
                SjelRangePill(from: item.installedVersion, to: latest, accent: .orange)
            }
            inspectorFacts([("Version", item.installedVersion), ("About", item.detail), ("Path", item.path)])
            inspectorActions { globalPackageActions(item) }
        }
    }

    @ViewBuilder
    private func globalPackageActions(_ item: GlobalPackageItem) -> some View {
        switch item.manager {
        case .uvTool:
            Button("Upgrade…") { pendingRemediation = .uvToolUpgrade(tool: item.name) }
            Button("Uninstall…") { pendingRemediation = .uvToolUninstall(tool: item.name) }
        case .npmGlobal:
            Button("Upgrade…") { pendingRemediation = .npmGlobalAction(package: item.name, uninstall: false) }
            Button("Uninstall…") { pendingRemediation = .npmGlobalAction(package: item.name, uninstall: true) }
        case .bunGlobal:
            Button("Upgrade…") { pendingRemediation = .bunGlobalAction(package: item.name, uninstall: false) }
            Button("Uninstall…") { pendingRemediation = .bunGlobalAction(package: item.name, uninstall: true) }
        case .uvPython:
            Button("Uninstall…") { pendingRemediation = .uvPythonUninstall(key: item.name) }
        case .cargo, .goBin, .appStore, .zedExtension, .vscodeExtension, .cursorExtension, .obsidianPlugin:
            if !item.path.isEmpty {
                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
            }
        }
    }

    // MARK: - Launch agents

    var shownAgents: [LaunchAgentItem] { snapshot.launchAgents.filter { matchesSearch($0.label) } }

    var agentsHeader: some View {
        let stale = snapshot.cleanupLaunchAgents.count
        return sectionHeader("Launch Agents", detail: sjelCount(snapshot.launchAgents.count, "agent") + (stale > 0 ? " · \(stale) stale" : "")) {}
    }

    @ViewBuilder
    var agentsContent: some View {
        actionNotices
        let agents = shownAgents, marked = markedItem
        if loading && snapshot.apps.isEmpty {
            loadingInventory
        } else if !agents.isEmpty {
            rowCard { ForEach(agents) { agentRow($0, item: .agent($0.id), marked: marked) } }
        } else if search.isEmpty {
            emptyList("No launch agents", "gearshape.2", "Refresh to read the LaunchAgents folders again.")
        } else {
            noSearchMatches
        }
    }

    func agentRow(_ agent: LaunchAgentItem, item: InspectedItem, marked: InspectedItem?) -> some View {
        let state = agentState(agent)
        return inspectorRow(agent.label, detail: [state?.text, agent.scope, agent.path].compactMap { $0 }.joined(separator: " · "),
                            systemImage: state == nil ? "gearshape.2" : "exclamationmark.triangle", tint: state?.tint ?? .secondary,
                            isSelected: marked == item) { inspect(item) }
    }

    private func agentState(_ agent: LaunchAgentItem) -> (text: String, tint: Color)? {
        agent.targetMissing ? ("missing target", .red) : agent.unusedAppName.map { ("unused app: \($0)", .orange) }
    }

    func agentInspector(_ agent: LaunchAgentItem) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.l) {
            agentSummary(agent)
            if isUserAgent(agent) {
                inspectorActions {
                    Button("Unload…") { pendingRemediation = .launchAgentBootout(path: agent.path, label: agent.label) }
                    if agent.targetMissing || agent.unusedAppName != nil {
                        Button("Trash…") { pendingRemediation = .trashLaunchAgent(path: agent.path, label: agent.label) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    func agentSummary(_ agent: LaunchAgentItem) -> some View {
        inspectorTitle(agent.label)
        FinanceFlow(spacing: 6) {
            badge(agent.scope, .secondary)
            if let state = agentState(agent) { badge(state.text, state.tint) }
        }
        inspectorFacts([("Program", agent.executablePath), ("File", agent.path)])
    }

    /// Sjel changes only the agents in the home folder.
    func isUserAgent(_ agent: LaunchAgentItem) -> Bool {
        agent.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents").path)
    }
}
