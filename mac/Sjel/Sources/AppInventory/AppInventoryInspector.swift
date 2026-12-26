import SjelKit
import SwiftUI

/// The inspector column of Apps & Security. It shows the item of the current detail route:
/// a decision (`sjel://decision/<id>`), a package (`sjel://mac/packages/<name>`), a project
/// (`sjel://mac/projects/<name>`), a technology (`sjel://mac/stack/<name>`) or a scanned target (`sjel://mac/security/<name>`).
/// Without one it shows the `InspectedItem`. Closing it returns to the page.
extension AppInventoryView {
    var inspectorShown: Binding<Bool> {
        Binding {
            isInspectorShown
        } set: { shown in
            guard !shown, isInspectorShown else { return }
            if navigator.current.isDetail { navigator.open(navigator.current.page) } else { inspected = nil }
        }
    }

    private var isInspectorShown: Bool {
        navigator.current.isDetail ? visibility(of: navigator.current) != .hidden : shownInspected != nil
    }

    var inspectorContent: some View {
        ScrollView {
            inspectorItem
                .padding(SjelSpacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .inspectorColumnWidth(min: 260, ideal: 320, max: 460)
    }

    @ViewBuilder
    var inspectorItem: some View {
        switch navigator.current {
        case .decision(let id): decisionInspector(id)
        case .package(let name): packageInspector(name)
        case .project(let name): projectInspector(name)
        case .technology(let name): technologyInspector(name)
        case .securityTarget(let name): targetInspector(name)
        default: inspectedContent
        }
    }

    @ViewBuilder
    private var inspectedContent: some View {
        switch shownInspected {
        case .finding(let id): findingInspector(id)
        case .posture(let id): postureInspector(id)
        case .event(let id): eventInspector(id)
        case .app(let id): if let app = snapshot.apps.first(where: { $0.id == id }) { appInspector(app) }
        case .brew(let id): if let package = snapshot.brewPackages.first(where: { $0.id == id }) { brewInspector(package) }
        case .global(let id): if let item = snapshot.globalPackages.first(where: { $0.id == id }) { globalPackageInspector(item) }
        case .agent(let id): if let agent = snapshot.launchAgents.first(where: { $0.id == id }) { agentInspector(agent) }
        case .cleanup(let entry): cleanupInspector(entry)
        case .radar(let id): if let item = snapshot.radarItems.first(where: { $0.id == id }) { radarInspector(item) }
        case .feed(let id): if let item = snapshot.feedTriageItems.first(where: { $0.id == id }) { feedInspector(item) }
        case .storage(let id): if let item = storageReport?.items.first(where: { $0.id == id }) { storageInspector(item) }
        case .repository(let name): repositoryInspector(name)
        case nil: EmptyView()
        }
    }

    /// Labelled facts of an installed item. Empty values are left out.
    @ViewBuilder
    func inspectorFacts(_ facts: [(label: String, value: String)]) -> some View {
        inspectorSection("Details") {
            ForEach(facts.filter { !$0.value.isEmpty }, id: \.label) { fact in
                VStack(alignment: .leading, spacing: 2) {
                    Text(fact.label).font(.footnote).foregroundStyle(SjelText.secondary)
                    Text(fact.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// A decision shows its own title in the path bar; other steps keep their route title.
    func breadcrumbTitle(_ route: SjelRoute) -> String {
        guard case .decision(let id) = route else { return route.title }
        return decisions.steps.first { $0.id == id }?.title ?? route.title
    }

    /// Every open update of one package across the projects: versions, who acts and why.
    @ViewBuilder
    func packageInspector(_ name: String) -> some View {
        let uses = PackageUse.find(name, in: (projectsOverview ?? projectPreview)?.projects ?? [])
        VStack(alignment: .leading, spacing: 14) {
            Text(name).font(.title3.weight(.semibold).monospaced())
            if uses.isEmpty {
                Text(projectsOverview == nil && projectPreview == nil
                     ? "Reading the project list…"
                     : "No project has an open update of \(name).")
                    .foregroundStyle(SjelText.secondary)
            } else {
                Text("Open updates in \(sjelCount(Set(uses.map(\.project.id)).count, "project"))")
                    .foregroundStyle(SjelText.secondary)
            }
            ForEach(uses) { use in
                let update = use.update
                inspectorSection(use.project.displayName) {
                    HStack(spacing: 6) {
                        SjelRangePill(from: update.current, to: update.latest,
                                      accent: update.kind == "security" ? .red : .orange)
                        SjelStatusPill(text: update.kind == "security" ? "Security" : "Routine",
                                       tint: update.kind == "security" ? .red : .secondary)
                        if update.isDev { SjelStatusPill(text: "dev") }
                    }
                    Text(Self.routeText(update))
                    if !update.reason.isEmpty { Text(update.reason).foregroundStyle(SjelText.secondary) }
                    if !update.ownerPackage.isEmpty, update.ownerPackage != update.package {
                        Text("Supplied by \(update.ownerPackage)\(update.ownerLabel.isEmpty ? "" : " (\(update.ownerLabel))")")
                            .foregroundStyle(SjelText.secondary)
                    }
                    if !update.location.isEmpty { Text(update.location).font(.caption.monospaced()).foregroundStyle(SjelText.secondary) }
                    HStack(spacing: 12) {
                        if let url = URL(string: update.advisoryURL), url.scheme == "https" {
                            Link(update.vuln.isEmpty ? "Advisory" : update.vuln, destination: url).buttonStyle(.sjelLink).fixedSize()
                        }
                        if let url = URL(string: update.changelogURL), url.scheme == "https" {
                            Link("Release notes", destination: url).buttonStyle(.sjelLink).fixedSize()
                        }
                        Button("Show in Finder") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: use.project.path)
                        }
                        .buttonStyle(.sjelLink)
                        .fixedSize()
                    }
                    .font(.callout)
                    .lineLimit(1)
                }
            }
        }
    }

    /// Who acts on an update, from `route` in `decisions.json`.
    static func routeText(_ update: ProjectPackageUpdate) -> String {
        switch update.route {
        case .automatic: "The autopilot applies it."
        case .you: "Needs you: no rule can apply it."
        case .upstream: "Waits for an upstream release."
        case .report: "Report only: Sjel does not change this project."
        case .ignored: "Ignored by the project policy."
        case .routine: "Routine update."
        case .snoozed: "Snoozed."
        case nil: "Who acts is unknown. Run a full scan."
        }
    }
}

/// One project's open update of a package.
struct PackageUse: Identifiable {
    let project: DeveloperProjectItem
    let update: ProjectPackageUpdate
    var id: String { project.id + "\n" + update.id }

    /// Security updates first, then by project name.
    static func find(_ package: String, in projects: [DeveloperProjectItem]) -> [Self] {
        projects
            .flatMap { project in project.updates.filter { $0.package == package }.map { Self(project: project, update: $0) } }
            .sorted { ($0.update.kind == "security" ? 0 : 1, $0.project.displayName) < ($1.update.kind == "security" ? 0 : 1, $1.project.displayName) }
    }
}
