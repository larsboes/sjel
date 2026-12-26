import SjelKit
import SwiftUI

/// Lists installed and declared packages decoded from the optional `packages` array in `stars.json`.
struct StarPackagesView: View {
    enum StateFilter: String, CaseIterable, Identifiable {
        case withFindings = "With Findings"
        case noVerdict = "No Verdict"
        var id: String { rawValue }
    }

    let packages: [StarList.Package]
    let search: String
    let selectRepository: (String) -> Void
    let openTechnology: (String) -> Void
    var decisionsForPackage: (StarList.Package) -> [NeedsYouStep] = { _ in [] }
    var openDecision: (String) -> Void = { _ in }

    @State private var kindFilter: String = "All"
    @State private var projectFilter: String = "All"
    @State private var stateFilters: Set<StateFilter> = []

    var body: some View {
        let kinds = Self.availableKinds(in: packages)
        let projects = Self.availableProjects(in: packages)
        let matching = packages.filter { $0.matches(search) }
        let byProject = projectFilter == "All" ? matching : matching.filter { pkg in pkg.uses.contains { $0.by == projectFilter } }
        let byState = Self.filter(byProject, states: stateFilters)
        let shown = (kindFilter == "All" ? byState : byState.filter { $0.kind == kindFilter })
            .sorted { ($1.projects.count, $0.name.lowercased()) < ($0.projects.count, $1.name.lowercased()) }

        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            if packages.isEmpty {
                ContentUnavailableView("No packages yet", systemImage: "shippingbox",
                                       description: Text("Packages appear here when stars.json includes them."))
                    .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                HStack(spacing: SjelSpacing.s) {
                    ScrollView(.horizontal) {
                        GlassEffectContainer(spacing: 0) {
                            HStack(spacing: 6) {
                                SjelChip("All", count: "\(byState.count)", isSelected: kindFilter == "All") { kindFilter = "All" }
                                ForEach(kinds, id: \.self) { kind in
                                    let count = byState.count { $0.kind == kind }
                                    SjelChip(Self.kindLabel(kind), count: "\(count)", isSelected: kindFilter == kind) {
                                        kindFilter = kind
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.never)

                    Picker("Project", selection: $projectFilter) {
                        Text("All projects").tag("All")
                        ForEach(projects, id: \.self) { project in Text(project).tag(project) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                }

                HStack(spacing: 6) {
                    ForEach(StateFilter.allCases) { item in
                        let count = Self.filter(byProject, states: [item]).count
                        SjelChip(item.rawValue, count: "\(count)", isSelected: stateFilters.contains(item)) {
                            if stateFilters.contains(item) { stateFilters.remove(item) } else { stateFilters.insert(item) }
                        }
                    }
                }

                if shown.isEmpty {
                    ContentUnavailableView("No matching packages", systemImage: "magnifyingglass",
                                           description: Text("Try another kind, project, or search term."))
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else {
                    SjelCard {
                        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { index, package in
                                packageRow(package)
                                if index + 1 < shown.count { Divider() }
                            }
                        }
                    }
                }
            }
        }
    }

    private func packageRow(_ package: StarList.Package) -> some View {
        HStack(alignment: .center, spacing: SjelSpacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if !package.repository.isEmpty {
                        Button(package.name) { selectRepository(package.repository) }
                            .buttonStyle(.sjelLink)
                            .fontWeight(.medium)
                    } else if !package.technology.isEmpty {
                        Button(package.name) { openTechnology(package.technology) }
                            .buttonStyle(.sjelLink)
                            .fontWeight(.medium)
                    } else {
                        Text(package.name).fontWeight(.medium)
                    }
                    SjelStatusPill(text: package.kindLabel, tint: .secondary)
                    if !package.verdict.isEmpty { SjelStatusPill(text: package.verdict, tint: verdictTint(package.verdict)) }
                    if package.urgentFindingCount > 0 || package.totalFindingCount > 0 {
                        let label = package.urgentFindingCount > 0
                            ? "\(package.urgentFindingCount) urgent"
                            : sjelCount(package.totalFindingCount, "finding")
                        let tint: Color = package.urgentFindingCount > 0 ? .red : .secondary
                        let steps = decisionsForPackage(package)
                        if steps.isEmpty {
                            SjelStatusPill(text: label, tint: tint)
                        } else {
                            StarDecisionButton(steps: steps, open: openDecision) {
                                HStack(spacing: 3) {
                                    SjelStatusPill(text: label, tint: tint)
                                    Image(systemName: "arrow.up.right").imageScale(.small).foregroundStyle(SjelText.secondary)
                                }
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .menuStyle(.button)
                            .menuIndicator(.hidden)
                        }
                    }
                }
                if !package.description.isEmpty {
                    Text(package.description)
                        .font(.footnote)
                        .foregroundStyle(SjelText.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: SjelSpacing.s)
            VStack(alignment: .trailing, spacing: 2) {
                Text(package.usageSummary)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(SjelText.secondary)
                    .fixedSize()
                if !package.versionsSummary.isEmpty {
                    Text(package.versionsSummary)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(SjelText.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func verdictTint(_ verdict: String) -> Color {
        switch verdict {
        case "adopt": .green
        case "trial": .blue
        case "assess": .orange
        default: .secondary
        }
    }

    static func filter(_ packages: [StarList.Package], states: Set<StateFilter>) -> [StarList.Package] {
        guard !states.isEmpty else { return packages }
        return packages.filter { pkg in
            if states.contains(.withFindings), !pkg.hasFindings { return false }
            if states.contains(.noVerdict), !pkg.verdict.isEmpty { return false }
            return true
        }
    }

    static func availableKinds(in packages: [StarList.Package]) -> [String] {
        let present = Set(packages.map(\.kind))
        let ordered = StarList.Package.knownKinds.filter { present.contains($0) }
        let extra = present.subtracting(ordered).sorted()
        return ordered + extra
    }

    static func availableProjects(in packages: [StarList.Package]) -> [String] {
        var names: Set<String> = []
        for pkg in packages {
            for use in pkg.uses where !use.by.isEmpty { names.insert(use.by) }
        }
        return names.sorted { a, b in
            if a == StarList.Package.globalHost { return false }
            if b == StarList.Package.globalHost { return true }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
    }

    private static func kindLabel(_ kind: String) -> String {
        StarList.Package(id: "", name: "", kind: kind, description: "", repository: "",
                         uses: [], technology: "", verdict: "", findings: nil).kindLabel
    }
}

/// Opens the one matching decision. With several, a menu names each of them.
struct StarDecisionButton<Label: View>: View {
    let steps: [NeedsYouStep]
    let open: (String) -> Void
    @ViewBuilder let label: Label

    var body: some View {
        if steps.count == 1 {
            Button { open(steps[0].id) } label: { label }
                .help(steps[0].title)
        } else {
            Menu {
                ForEach(steps) { step in Button(step.title) { open(step.id) } }
            } label: { label }
                .fixedSize()
                .help("Choose one of \(steps.count) decisions.")
        }
    }
}
