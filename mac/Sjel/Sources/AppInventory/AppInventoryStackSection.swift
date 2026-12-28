import SjelKit
import SwiftUI

/// The Stack tab: which technology for what, and which project uses it. The judgement comes from the notes
/// in the vault, so there is nothing to edit here.
extension AppInventoryView {
    enum StackMode: String, CaseIterable, Identifiable {
        case list = "List"
        case graph = "Graph"
        case connections = "Connections"
        case map = "Map"
        case curated = "My Set"
        case packages = "Packages"
        var id: String { rawValue }
    }

    static let connections = SavedAnswerModel(SjelPaths.map)
    static let connectionsScreen = SavedAnswerModel(SjelPaths.mapScreen)
    static let stackModeDefaultsKey = "sjel.stack.mode"

    /// Shows the last result at once, then measures again. `stack.py` takes about a second.
    func loadStack() async {
        guard !stackLoading else { return }
        stackLoading = true
        if stack == nil { stack = await Task.detached(priority: .userInitiated) { AppInventoryScanner.loadStack() }.value }
        stackError = await AppInventoryScanner.updateStack()
        if stackError == nil {
            let loaded = await Task.detached(priority: .userInitiated) { AppInventoryScanner.loadStack() }.value
            if let loaded { stack = loaded } else { stackError = "Sjel cannot read the technology list. Install the current version of Sjel." }
        }
        stackLoading = false
    }

    var stackHeader: some View {
        sectionHeader("Technology Stack", detail: usesStarData ? starSummary : stackSummary) {
            Picker("View", selection: $stackMode) {
                ForEach(StackMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityIdentifier("sjel.apps.stackMode")
            .onAppear {
                #if DEBUG
                if isSnapshot { return }
                #endif
                if let saved = UserDefaults.standard.string(forKey: Self.stackModeDefaultsKey),
                   let mode = StackMode(rawValue: saved), stackMode != mode {
                    stackMode = mode
                }
            }
            .onChange(of: stackMode) { _, mode in
                #if DEBUG
                if isSnapshot { return }
                #endif
                UserDefaults.standard.set(mode.rawValue, forKey: Self.stackModeDefaultsKey)
            }
            Button("Open in Obsidian") { SjelPaths.openInObsidian("Knowledge/Technologies/Technologies") }.fixedSize()
        }
    }

    private var stackSummary: String {
        guard let stack else { return "What to use for a job, and which project uses it." }
        let inUse = stack.technologies.count { !$0.projects.isEmpty }, proposed = stack.technologies.count(where: \.proposed)
        return ["\(stack.technologies.count) technologies", "\(inUse) in projects", proposed > 0 ? "\(sjelCount(proposed, "verdict")) to confirm" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    var stackContent: some View {
        switch stackMode {
        case .connections: MacConnectionsView(model: Self.connections, screen: Self.connectionsScreen, search: search) { navigator.open($0) }
        case .map: starMapContent
        case .curated: starCuratedContent
        case .packages: starPackagesContent
        case .list, .graph: technologyContent
        }
    }

    @ViewBuilder
    private var technologyContent: some View {
        if let stackError { noticeLine(stackError, systemImage: "exclamationmark.triangle.fill", tint: .red) }
        if let stack {
            let areas = stack.areas(matching: search), route = markedRoute
            if stackMode == .graph, case .technology(let name) = route, let technology = stack.technology(name) {
                SjelCard {
                    StackGraph(technology: technology, neighbors: stack.neighbors(of: technology), stack: stack) { navigator.open($0) }
                }
            } else if areas.isEmpty {
                if search.isEmpty {
                    emptyList("No technologies", "square.stack.3d.up", "The notes in Knowledge/Technologies appear here.")
                } else {
                    noSearchMatches
                }
            } else if stackMode == .graph {
                stackClusters(areas)
            } else {
                ForEach(areas, id: \.name) { area in
                    rowCard("\(area.name) (\(area.technologies.count))") {
                        ForEach(area.technologies) { technologyRow($0, route: route) }
                    }
                }
            }
            if stackMode == .list, search.isEmpty { stackGaps(stack) }
        } else if stackLoading {
            loadingList("Reading the technology notes…")
        } else if stackError == nil {
            emptyList("No technology list", "square.stack.3d.up", "Refresh to read the notes and the projects.")
        }
    }

    private func technologyRow(_ technology: TechnologyStack.Technology, route: SjelRoute?) -> some View {
        let counts = [technology.findings.isEmpty ? nil : sjelCount(technology.findings.count, "finding"),
                      technology.projects.isEmpty ? nil : sjelCount(technology.projects.count, "project")].compactMap { $0 }
        return inspectorRow(technology.name, detail: technology.use,
                            systemImage: technology.findings.isEmpty ? "square.stack.3d.up" : "exclamationmark.shield",
                            tint: technology.findings.isEmpty ? .secondary : (technology.hasUrgentFinding ? .red : .orange),
                            isSelected: route == .technology(technology.name)) {
            toggle(.technology(technology.name))
        } trailing: {
            HStack(spacing: SjelSpacing.s) {
                Text(counts.joined(separator: " · ")).font(.callout.monospacedDigit()).foregroundStyle(SjelText.secondary)
                verdictPill(technology)
            }
        }
    }

    /// A question mark marks a verdict that the owner has not confirmed.
    @ViewBuilder
    private func verdictPill(_ technology: TechnologyStack.Technology) -> some View {
        if !technology.verdict.isEmpty {
            badge(technology.verdict + (technology.proposed ? "?" : ""), verdictTint(technology.verdict))
                .help(technology.proposed ? "Proposed by an agent. Not confirmed." : "The verdict of the note")
                .accessibilityLabel(technology.proposed ? "Proposed verdict \(technology.verdict)" : "Verdict \(technology.verdict)")
        }
    }

    private func verdictTint(_ verdict: String) -> Color {
        switch verdict {
        case "adopt": .green
        case "trial": .blue
        case "assess": .orange
        default: .secondary
        }
    }

    /// Without a selection the graph shows the areas. Lines between all technologies would hide their names.
    private func stackClusters(_ areas: [(name: String, technologies: [TechnologyStack.Technology])]) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            Text("Select a technology to see what it connects to and which projects use it.").foregroundStyle(SjelText.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: SjelSpacing.m, alignment: .top)], alignment: .leading, spacing: SjelSpacing.m) {
                ForEach(areas, id: \.name) { area in
                    SjelCard {
                        Text(area.name).font(.subheadline.weight(.semibold)).foregroundStyle(SjelText.secondary)
                        FinanceFlow(spacing: 6, lineSpacing: 6) {
                            ForEach(area.technologies) { technology in
                                SjelChip(technology.name, isSelected: false) { navigator.open(.technology(technology.name)) }
                                    .help(technology.use)
                            }
                        }
                    }
                }
            }
        }
    }

    /// What the notes leave out, and what is wrong with them.
    @ViewBuilder
    private func stackGaps(_ stack: TechnologyStack) -> some View {
        if !stack.noNote.isEmpty {
            rowCard("No note yet (\(stack.noNote.count))") {
                ForEach(stack.noNote, id: \.package) { entry in
                    TodayRow(entry.package, detail: "Used in \(entry.projects.joined(separator: ", "))", systemImage: "questionmark.square.dashed")
                        .padding(.vertical, SjelSpacing.xs)
                }
            }
        }
        if !stack.problems.isEmpty {
            rowCard("Problems (\(stack.problems.count))") {
                ForEach(Array(stack.problems.enumerated()), id: \.offset) { _, problem in
                    TodayRow(problem.note, detail: problem.message, systemImage: "exclamationmark.triangle", tint: .orange)
                        .padding(.vertical, SjelSpacing.xs)
                }
            }
        }
    }

    // MARK: - Inspector

    @ViewBuilder
    func technologyInspector(_ name: String) -> some View {
        if let stack, let technology = stack.technology(name) {
            let neighbors = stack.neighbors(of: technology)
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                inspectorTitle(technology.name)
                FinanceFlow(spacing: 6) {
                    verdictPill(technology)
                    badge(technology.area, .secondary)
                    if !technology.installed.isEmpty { badge("Installed \(technology.installed)", .secondary) }
                }
                inspectorSection("What for") {
                    Text(technology.use.isEmpty ? "The note does not say it." : technology.use.prefix(1).uppercased() + technology.use.dropFirst())
                    if !technology.because.isEmpty { Text(technology.because).foregroundStyle(SjelText.secondary) }
                    if technology.proposed { Text("An agent proposed the verdict. Confirm or change it in the note.").foregroundStyle(SjelText.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
                inspectorActions {
                    Button(technology.hasNote ? "Open Note" : "Open List in Obsidian") { SjelPaths.openInObsidian(technology.note) }
                }
                if !technology.insteadOf.isEmpty { inspectorSection("Instead of") { references(technology.insteadOf, in: stack) } }
                if !neighbors.isEmpty { inspectorSection("Connects to") { references(neighbors, in: stack) } }
                technologyProjects(technology)
                technologyFindings(technology)
                technologyLinks(technology.links)
            }
        } else if stack == nil, stackError == nil {
            ProgressView("Reading the technology notes…").controlSize(.small)
        } else {
            ContentUnavailableView("Technology not found", systemImage: "square.stack.3d.up", description: Text("The technology list does not have it."))
        }
    }

    /// A name in the list selects that technology. Other names are plain text.
    private func references(_ references: [TechnologyStack.Reference], in stack: TechnologyStack) -> some View {
        ForEach(references, id: \.name) { reference in
            HStack(spacing: 6) {
                if stack.technology(reference.name) != nil {
                    Button(reference.name) { navigator.open(.technology(reference.name)) }.buttonStyle(.sjelLink)
                } else {
                    Text(reference.name)
                }
                if reference.inferred { Text("inferred").font(.footnote).foregroundStyle(SjelText.secondary) }
            }
        }
    }

    @ViewBuilder
    private func technologyProjects(_ technology: TechnologyStack.Technology) -> some View {
        inspectorSection(technology.projects.isEmpty ? "Used in" : "Used in \(sjelCount(technology.projects.count, "project"))") {
            if !technology.where.isEmpty { Text(technology.where).fixedSize(horizontal: false, vertical: true) }
            if technology.projects.isEmpty {
                Text(technology.packages.isEmpty ? "The notes give no package name, so Sjel cannot find its projects."
                     : "No manifest in ~/Developer declares it.")
                    .foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(technology.projects) { project in
                VStack(alignment: .leading, spacing: 2) {
                    Button(project.name) { navigator.open(.project(project.name)) }.buttonStyle(.sjelLink)
                    ForEach(project.lines, id: \.self) { Text($0).font(.footnote) }
                    if project.findings > 0 {
                        Text("\(sjelCount(project.findings, "finding")) in the whole project").font(.footnote).foregroundStyle(SjelText.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func technologyFindings(_ technology: TechnologyStack.Technology) -> some View {
        let byTarget = Dictionary(grouping: technology.findings, by: \.target)
        if !byTarget.isEmpty {
            inspectorSection("Open findings (\(technology.findings.count))") {
                ForEach(byTarget.keys.sorted(), id: \.self) { target in
                    let findings = byTarget[target] ?? []
                    VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                        Button(target) { navigator.open(.securityTarget(target)) }.buttonStyle(.sjelLink)
                        ForEach(Array(findings.prefix(3).enumerated()), id: \.offset) { _, finding in
                            HStack(spacing: 6) {
                                badge(finding.severity, finding.urgent ? .red : .orange)
                                Text("\(finding.package) \(finding.version)").font(.footnote).lineLimit(1)
                            }
                            .help(finding.vuln + (finding.fixedIn.isEmpty ? "" : ", fixed in \(finding.fixedIn)"))
                        }
                        if findings.count > 3 { Text("+ \(findings.count - 3) more").font(.footnote).foregroundStyle(SjelText.secondary) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func technologyLinks(_ links: [String]) -> some View {
        let urls = links.compactMap(URL.init(string:)).filter { $0.scheme == "https" }
        if !urls.isEmpty {
            inspectorSection("Links") {
                ForEach(urls, id: \.self) { url in
                    Link((url.host() ?? "") + (url.path().count > 1 ? url.path() : ""), destination: url)
                        .buttonStyle(.sjelLink).lineLimit(1).truncationMode(.middle).help(url.absoluteString)
                }
            }
        }
    }
}
