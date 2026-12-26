import SjelKit
import SwiftUI

extension AppInventoryView {
    func totalCleanupCount() -> Int {
        snapshot.unusedApps.count
            + snapshot.brewOrphans.count
            + snapshot.cleanupLaunchAgents.count
            + snapshot.deprecatedBrew.count
            + dormantProjects.count
    }

    func markKeep(scope: String, name: String, keep: Bool) {
        Task {
            do {
                let msg = try await SecurityRemediationRunner.keepItem(scope: scope, name: name, keep: keep)
                remediationBanner = msg
                await refresh()
            } catch {
                securityError = error.localizedDescription
            }
        }
    }

    private var dormantProjects: [DeveloperProjectItem] {
        (projectsOverview?.projects ?? []).filter { $0.isDormant && $0.reclaimableBytes > 0 }
    }

    // The lists as shown. The header keeps the totals, so a filter does not look like a finished cleanup.
    private var shownOrphans: [BrewPackageItem] { snapshot.brewOrphans.filter { matchesSearch($0.name) } }
    private var shownCleanupAgents: [LaunchAgentItem] { snapshot.cleanupLaunchAgents.filter { matchesSearch($0.label) } }
    private var shownUnusedApps: [InstalledAppItem] { snapshot.unusedApps.filter { matchesSearch($0.name, $0.bundleID) } }
    private var shownDeprecated: [BrewPackageItem] { snapshot.deprecatedBrew.filter { matchesSearch($0.name) } }
    private var shownDormantProjects: [DeveloperProjectItem] { dormantProjects.filter { matchesSearch($0.displayName) } }
    private var matchingUnusedTools: [BrewPackageItem] { snapshot.unusedBrewLeaves.filter { matchesSearch($0.name) } }
    /// The first ones only: the list can be long, and one removal can change it.
    private var shownUnusedTools: [BrewPackageItem] { Array(matchingUnusedTools.prefix(25)) }

    private var noCleanupMatches: Bool {
        shownOrphans.isEmpty && shownCleanupAgents.isEmpty && shownUnusedApps.isEmpty && shownDeprecated.isEmpty
            && shownDormantProjects.isEmpty && matchingUnusedTools.isEmpty
    }

    func isListed(_ entry: CleanupEntry) -> Bool {
        switch entry {
        case .orphan(let id): shownOrphans.contains { $0.id == id }
        case .agent(let id): shownCleanupAgents.contains { $0.id == id }
        case .app(let id): shownUnusedApps.contains { $0.id == id }
        case .deprecated(let id): shownDeprecated.contains { $0.id == id }
        case .unusedTool(let id): shownUnusedTools.contains { $0.id == id }
        case .caches(let id): shownDormantProjects.contains { $0.id == id }
        }
    }

    var cleanupHeader: some View {
        sectionHeader("Used vs. Unused & Cleanup Queue",
                      detail: "\(snapshot.unusedApps.count) unused apps · \(snapshot.brewOrphans.count) Brew orphans · \(snapshot.unusedBrewLeaves.count) unused CLI tools · \(snapshot.cleanupLaunchAgents.count) stale agents · \(dormantProjects.count) dormant caches") {
            if !snapshot.brewOrphans.isEmpty {
                Button("Autoremove Brew Orphans (\(snapshot.brewOrphans.count))…") { pendingRemediation = .brewAutoremove }
                    .buttonStyle(.glassProminent)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    var cleanupContent: some View {
        actionNotices
        if loading && snapshot.apps.isEmpty {
            loadingInventory
        } else if totalCleanupCount() == 0 && snapshot.unusedBrewLeaves.isEmpty {
            emptyList("Everything looks lean and used", "sparkles",
                      "No unused apps (>90d), orphan Homebrew dependencies, dead LaunchAgents, or dormant build caches detected.")
        } else if noCleanupMatches {
            noSearchMatches
        } else {
            let marked = markedItem, owners = snapshot.caskOwners
            cleanupCard("Homebrew orphan dependencies", shownOrphans) {
                cleanupRow(.orphan($0.id), marked, $0.name, "Installed as dependency · nothing currently depends on it", "shippingbox")
            }
            cleanupCard("Orphaned and unused-app launch agents", shownCleanupAgents) { agentRow($0, item: .cleanup(.agent($0.id)), marked: marked) }
            cleanupCard("Unused apps, not opened for 90 days or never", shownUnusedApps) { app in
                let states = [owners.owner(name: app.name, path: app.path).cask != nil ? "cask" : nil, app.isDuplicateInstall ? "duplicate" : nil,
                              app.lastUsedDate.map { "Last opened \($0.formatted(.relative(presentation: .named)))" } ?? "Never opened", app.path]
                cleanupRow(.app(app.id), marked, app.name, states.compactMap { $0 }.joined(separator: " · "), "app")
            }
            cleanupCard("Deprecated Homebrew packages", shownDeprecated) {
                cleanupRow(.deprecated($0.id), marked, $0.name, $0.usedBy.isEmpty ? "No reverse dependents" : "Used by: \($0.usedBy.joined(separator: ", "))",
                           "exclamationmark.triangle", tint: .red)
            }
            cleanupCard("Unused CLI tools, 0 hits in ~/.zsh_history", shownUnusedTools, total: matchingUnusedTools.count) {
                cleanupRow(.unusedTool($0.id), marked, $0.name, "Explicitly installed · no reverse dependents · 0 shell history mentions", "terminal")
            }
            cleanupCard("Dormant project build caches, no commit for 90 days", shownDormantProjects) {
                cleanupRow(.caches($0.id), marked, $0.displayName,
                           "\(StorageReport.format($0.reclaimableBytes)) · last commit \($0.lastCommit) · \($0.reclaimableDirs.joined(separator: ", "))", "folder")
            }
        }
    }

    @ViewBuilder
    private func cleanupCard<Item: Identifiable, Row: View>(_ title: String, _ items: [Item], total: Int? = nil,
                                                            @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        if !items.isEmpty {
            let count = total.map { $0 > items.count ? "\(items.count) of \($0)" : "\($0)" } ?? "\(items.count)"
            rowCard("\(title) (\(count))") { ForEach(items) { row($0) } }
        }
    }

    private func cleanupRow(_ entry: CleanupEntry, _ marked: InspectedItem?, _ title: String, _ detail: String, _ systemImage: String, tint: Color = .secondary) -> some View {
        inspectorRow(title, detail: detail, systemImage: systemImage, tint: tint, isSelected: marked == .cleanup(entry)) { inspect(.cleanup(entry)) }
    }

    // MARK: - Inspector

    func cleanupInspector(_ entry: CleanupEntry) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.l) {
            switch entry {
            case .orphan(let id):
                if let package = snapshot.brewOrphans.first(where: { $0.id == id }) {
                    brewSummary(package)
                    inspectorActions { uninstallButton(package) }
                }
            case .unusedTool(let id):
                if let package = snapshot.unusedBrewLeaves.first(where: { $0.id == id }) {
                    brewSummary(package)
                    inspectorActions {
                        Button("Keep") { markKeep(scope: "brew", name: package.name, keep: true) }
                        uninstallButton(package)
                    }
                }
            case .deprecated(let id):
                if let package = snapshot.deprecatedBrew.first(where: { $0.id == id }) {
                    brewSummary(package)
                    inspectorActions {
                        Button("Watch Replacement…") {
                            radarSheetPrefill = AddRadarItemSheet.Prefill(
                                tool: "", category: package.isCask ? "App" : "CLI", status: "watching", replaces: package.name,
                                notes: "Replacement for deprecated \(package.name)"
                            )
                        }
                        uninstallButton(package)
                    }
                }
            case .agent(let id):
                if let agent = snapshot.cleanupLaunchAgents.first(where: { $0.id == id }) {
                    agentSummary(agent)
                    inspectorActions {
                        Button("Keep") { markKeep(scope: "agent", name: agent.label, keep: true) }
                        if isUserAgent(agent) {
                            Button("Unload & Trash…") { pendingRemediation = .trashLaunchAgent(path: agent.path, label: agent.label) }
                        }
                    }
                }
            case .app(let id):
                if let app = snapshot.unusedApps.first(where: { $0.id == id }) {
                    appSummary(app)
                    removeAppActions(app)
                }
            case .caches(let id):
                if let project = dormantProjects.first(where: { $0.id == id }) {
                    inspectorTitle(project.displayName)
                    inspectorFacts([
                        ("Size", StorageReport.format(project.reclaimableBytes)), ("Folders", project.reclaimableDirs.joined(separator: ", ")),
                        ("Last commit", project.lastCommit), ("Path", project.path),
                    ])
                    inspectorActions {
                        Button("Reclaim Caches…") {
                            pendingRemediation = .cleanProjectCaches(projectPath: project.path, projectName: project.displayName)
                        }
                    }
                }
            }
        }
    }

    /// The preview names the packages that use it.
    private func uninstallButton(_ package: BrewPackageItem) -> some View {
        Button("Uninstall…") {
            let notes = package.usedBy.isEmpty ? [] : ["Used by: \(package.usedBy.joined(separator: ", "))"]
            pendingRemediation = .brewUninstall(packages: [package.name], isCask: package.isCask, impactNotes: notes)
        }
    }
}

/// One row of the Cleanup tab. A package can be in more than one group.
enum CleanupEntry: Equatable {
    case orphan(BrewPackageItem.ID)
    case agent(LaunchAgentItem.ID)
    case app(InstalledAppItem.ID)
    case deprecated(BrewPackageItem.ID)
    case unusedTool(BrewPackageItem.ID)
    case caches(DeveloperProjectItem.ID)
}
