import AppKit
import SwiftUI
import SjelKit

/// The Projects tab: one line per project. The inspector holds the updates and the actions.
extension AppInventoryView {
    var projectsHeader: some View {
        let overview = projectsOverview
        return VStack(alignment: .leading, spacing: SjelSpacing.m) {
            sectionHeader("Projects & Updatable Libraries", detail: projectsSummary(overview)) {
                Toggle("Updates only", isOn: $projectsOnlyWithUpdates)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                    .fixedSize()
                checkUpdatesButton
                if let overview, overview.updateAllCount > 0 {
                    Button("Update All (\(overview.updateAllCount))…", systemImage: "arrow.up.circle") {
                        pendingRemediation = .updateAll(
                            maxRisk: "review",
                            securityOnly: !overview.checkedLiveUpdates,
                            projectPaths: pendingProjectPaths
                        )
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(projectsLoading)
                    .fixedSize()
                    .help("Preview, then apply every security fix and minor update across all projects. Major bumps stay manual.")
                    .accessibilityIdentifier("sjel.apps.updateAllProjects")
                }
            }

            if let overview, !overview.groups.isEmpty {
                chipRow {
                    projectGroupPill("All", count: overview.totalProjects)
                    ForEach(overview.groups) { projectGroupPill($0.name, count: $0.projectCount) }
                }
            }
        }
    }

    /// The projects that the filters and the search leave in the list.
    var shownProjects: [DeveloperProjectItem] {
        (projectsOverview?.projects ?? []).filter { p in
            (selectedProjectGroup == "All" || p.group == selectedProjectGroup)
                && (!projectsOnlyWithUpdates || !p.updates.isEmpty)
                && (matchesSearch(p.name, p.group) || p.ecosystems.contains { matchesSearch($0) } || p.updates.contains { matchesSearch($0.package) })
        }
    }

    @ViewBuilder
    var projectsContent: some View {
        let byGroup = Dictionary(grouping: shownProjects, by: \.group)
        let visibleGroups = (projectsOverview?.groups ?? []).map(\.name).filter { byGroup[$0] != nil }

        actionNotices
        autopilotPanel
        if projectsLoading && projectsOverview == nil {
            loadingList("Scanning ~/Developer projects…")
        } else if visibleGroups.isEmpty {
            emptyList(
                projectsOnlyWithUpdates ? "No pending updates in this group" : "No matching projects",
                projectsOnlyWithUpdates ? "checkmark.circle" : "folder",
                projectsOnlyWithUpdates
                    ? "Click ↻ to check for routine library updates, or uncheck Updates only."
                    : "Adjust the group filter or search query."
            )
        } else {
            let route = markedRoute
            ForEach(visibleGroups, id: \.self) { group in
                let projects = byGroup[group] ?? []
                rowCard("\(group) (\(projects.count))") {
                    ForEach(projects) { projectRow($0, route: route) }
                }
            }
        }
    }

    private func projectsSummary(_ overview: ProjectsOverviewSnapshot?) -> String {
        guard let overview else { return "Groups local ~/Developer repos and surfaces security & library updates." }
        let majors = overview.projects.reduce(0) { $0 + $1.updateCounts.major }
        return [
            "\(overview.totalProjects) projects",
            "\(overview.updateAllCount) ready for Update All",
            majors > 0 ? "\(majors) major to review" : nil,
            overview.checkedLiveUpdates ? nil : "check (↻) for routine updates",
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private var checkUpdatesButton: some View {
        Button {
            Task { await loadProjects(checkUpdates: true) }
        } label: {
            if projectsLoading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
        }
        .buttonStyle(.glass)
        .disabled(projectsLoading)
        .help("Check Bun, npm, uv, Cargo and Go for routine library updates")
        .accessibilityLabel("Check Library Updates")
    }

    private func projectGroupPill(_ name: String, count: Int) -> some View {
        SjelChip(name, count: "\(count)", isSelected: selectedProjectGroup == name) {
            selectedProjectGroup = name
        }
        .glassEffectID("project.\(name)", in: pillGlass)
    }

    private func projectRow(_ project: DeveloperProjectItem, route: SjelRoute?) -> some View {
        let counts = project.updateCounts
        let icon: (name: String, tint: Color) = counts.security > 0 ? ("exclamationmark.shield", .red)
            : (counts.minor > 0 ? ("arrow.up.circle", .orange) : ("folder", .secondary))
        return inspectorRow(project.displayName, detail: project.summaryLine, systemImage: icon.name, tint: icon.tint,
                            isSelected: route == .project(project.name)) { toggle(.project(project.name)) }
    }

    // MARK: - Inspector

    @ViewBuilder
    func projectInspector(_ name: String) -> some View {
        if let project = projectsOverview?.projects.first(where: { $0.name == name }) {
            let visible = project.updates.filter { showSnoozedUpdates || !$0.snoozed }
            let active = project.updatableUpdates
            let selected = selectedProjectPackages[project.id] ?? []
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                    Text(project.displayName).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Text(project.ecosystems.joined(separator: " · ")).foregroundStyle(SjelText.secondary)
                }
                inspectorSection("Checkout") {
                    let facts = [project.branch, project.dirtyCount > 0 ? "\(project.dirtyCount) uncommitted" : "",
                                 project.lastCommit.isEmpty ? "" : "last commit \(project.lastCommit)"].filter { !$0.isEmpty }
                    Text(facts.isEmpty ? "No branch" : facts.joined(separator: " · "))
                    if let help = Self.policyHelp[project.policy] {
                        Text("Policy \(project.policy): \(help)").foregroundStyle(SjelText.secondary)
                    }
                }
                if !project.securityVerdict.isEmpty || !project.securityNote.isEmpty {
                    inspectorSection("Verdict") {
                        if !project.securityVerdict.isEmpty {
                            badge(project.securityVerdict, ["ok", "accept"].contains(project.securityVerdict) ? .green : .orange)
                        }
                        if !project.securityNote.isEmpty { Text(project.securityNote) }
                    }
                }
                inspectorActions {
                    if !active.isEmpty { updateButton(project, selected: selected) }
                    projectMenu(project)
                }
                inspectorSection(active.isEmpty ? "Waiting updates (\(visible.count))" : "Upgradeable packages (\(active.count))") {
                    if project.updates.contains(where: \.snoozed) {
                        Toggle("Show snoozed", isOn: $showSnoozedUpdates).toggleStyle(.checkbox)
                    }
                    if visible.isEmpty {
                        Text(project.updateCheckNote.isEmpty ? "No upgradeable packages detected." : "Live check skipped: \(project.updateCheckNote)")
                            .foregroundStyle(SjelText.secondary)
                    }
                    LazyVStack(alignment: .leading, spacing: SjelSpacing.m) {
                        ForEach(visible) { projectUpdateRow($0, project: project, selected: selected) }
                    }
                }
            }
        } else if projectsOverview == nil, projectsLoading || !queueLoaded {
            ProgressView("Reading the project list…").controlSize(.small)
        } else if projectsOverview == nil {
            ContentUnavailableView("Project list unavailable", systemImage: "exclamationmark.triangle", description: Text("Refresh to read it again."))
        } else {
            ContentUnavailableView("Project not found", systemImage: "folder", description: Text("The project list no longer has it."))
        }
    }

    private func updateButton(_ project: DeveloperProjectItem, selected: Set<String>) -> some View {
        let selection = project.chosenUpdates(selected)
        return Button(selection.map { "Update Selected (\($0.count))…" } ?? "Update…") {
            guard let chosen = selection else {
                // Updates can belong to several subprojects; update-all plans one job per owner.
                pendingRemediation = .updateAll(
                    maxRisk: "breaking",
                    securityOnly: !(projectsOverview?.checkedLiveUpdates ?? false),
                    project: project.name,
                    projectPaths: [project.path]
                )
                return
            }
            let owners = Set(chosen.map(\.ownerPath).filter { !$0.isEmpty })
            let path = owners.count == 1 ? (owners.first ?? project.path) : project.path
            let packages = chosen.map { $0.ownerPackage.isEmpty ? $0.package : $0.ownerPackage }
            pendingRemediation = .projectUpdate(
                projectPath: path,
                projectName: path == project.path ? project.displayName : URL(fileURLWithPath: path).lastPathComponent,
                packages: NSOrderedSet(array: packages).array as? [String] ?? packages,
                impactNotes: chosen.filter { $0.risk != .safe }.flatMap { update in
                    update.impactReasons
                        .filter { !$0.hasPrefix("Fixes ") && !$0.contains("uncommitted git change") }
                        .map { "\(update.package): \($0)" }
                }
            )
        }
        .disabled(selection?.isEmpty == true)
        .help(selection?.isEmpty == true ? "The selected updates are gone or snoozed. Clear the selection in the menu." : "")
    }

    private func projectMenu(_ project: DeveloperProjectItem) -> some View {
        moreMenu {
            if selectedProjectPackages[project.id]?.isEmpty == false {
                Button("Clear Selection") { selectedProjectPackages[project.id] = nil }
            }
            if !project.upgradeCommand.isEmpty {
                Button("Copy Update Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(project.upgradeCommand, forType: .string)
                }
            }
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path)])
            }
            Button("Audit with \(securityAgent.label)") { runSecurityAgent(["audit", project.path]) }
        }
    }

    private func projectUpdateRow(_ u: ProjectPackageUpdate, project: DeveloperProjectItem, selected: Set<String>) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            HStack(spacing: 6) {
                if !u.snoozed && u.autoUpdatable {
                    Toggle("Select \(u.package)", isOn: Binding(
                        get: { selected.contains(u.package) },
                        set: { checked in
                            if checked { selectedProjectPackages[project.id, default: []].insert(u.package) }
                            else { selectedProjectPackages[project.id]?.remove(u.package) }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                }
                Button(u.package) { navigator.open(.package(u.package)) }
                    .buttonStyle(.sjelLink)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .help("Show every project with an open update of \(u.package)")
                Spacer(minLength: SjelSpacing.xs)
                if let url = URL(string: u.changelogURL), !u.changelogURL.isEmpty {
                    Link(destination: url) { Image(systemName: "doc.text") }
                        .buttonStyle(.sjelLink)
                        .help("View release notes / versions for \(u.package)")
                        .accessibilityLabel("Release notes of \(u.package)")
                }
                snoozeButton(u, project: project)
            }
            Text("\(u.current) → \(u.latest)").font(.footnote.monospacedDigit())
            HStack(spacing: 6) {
                if u.kind == "security" { badge("Security", .red) }
                riskBadge(u.risk)
                if !u.autoUpdatable { badge(u.route == .upstream ? "Waits upstream" : "Manual", .secondary) }
                if u.isDev { badge("dev", .secondary) }
                if u.snoozed { badge("snoozed", .secondary) }
            }
            // The checkout section already shows uncommitted changes.
            let notes = [u.kind == "security" ? "" : u.ecosystem, u.ownerLabel, u.autoUpdatable ? "" : u.reason].filter { !$0.isEmpty }
                + u.impactReasons.filter { !$0.contains("uncommitted git change") && $0 != u.reason }
            if !notes.isEmpty {
                Text(notes.joined(separator: " · ")).foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func snoozeButton(_ u: ProjectPackageUpdate, project: DeveloperProjectItem) -> some View {
        if !u.snoozed {
            Button("Snooze", systemImage: "eye.slash") {
                snoozeUpdate(scope: "project", target: project.name, package: u.package, version: u.latest)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Snooze \(u.package) \(u.latest)")
        } else if let pin = UpdatePinItem.active(in: snapshot.updatePins, scope: "project", target: project.name, package: u.package, version: u.latest) {
            Button("Unsnooze") { unsnoozeUpdate(id: pin.id) }
                .buttonStyle(.glass)
                .controlSize(.small)
        }
    }
}

extension DeveloperProjectItem {
    var updatableUpdates: [ProjectPackageUpdate] { updates.filter { !$0.snoozed && $0.autoUpdatable } }

    /// The selected updates that can still run. Nil without a selection, which means all of them.
    func chosenUpdates(_ selected: Set<String>) -> [ProjectPackageUpdate]? {
        selected.isEmpty ? nil : updatableUpdates.filter { selected.contains($0.package) }
    }

    /// The detail of its one-line row: the open updates, then what makes the project special.
    var summaryLine: String {
        let counts = updateCounts
        let parts = [
            counts.security > 0 ? "\(counts.security) security" : nil,
            counts.minor > 0 ? "\(counts.minor) minor" : nil,
            counts.major > 0 ? "\(counts.major) major" : nil,
            waitingUpdateCount > 0 ? "\(waitingUpdateCount) waiting" : nil,
            policy == "auto" ? nil : policy,
            dirtyCount > 0 ? "\(dirtyCount) uncommitted" : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? "No known updates" : parts.joined(separator: " · ")
    }
}
