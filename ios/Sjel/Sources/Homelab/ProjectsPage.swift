import SjelKit
import SwiftUI

/// All projects by group. A project shows only what is open in it. The Search tab finds one by name.
struct ProjectsPage: View {
    let model: SavedAnswerModel<HomelabProjects>
    @State private var filter = HomelabProjects.Filter.all

    var body: some View {
        let groups = model.answer?.groups(filter: filter) ?? []
        SjelGroupPage(hour: TodayClock.hour) {
            AnswerLine(model: model)
            if model.answer != nil {
                ScrollView(.horizontal) {
                    GlassEffectContainer(spacing: SjelSpacing.s) {
                        HStack(spacing: SjelSpacing.s) {
                            ForEach(HomelabProjects.Filter.allCases, id: \.self) { one in
                                SjelChip(one.rawValue.capitalized, isSelected: filter == one) { filter = one }
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden).scrollClipDisabled()
            } else if model.problem == nil, model.hasServer {
                ProgressView().frame(maxWidth: .infinity).padding(.top, SjelSpacing.xl)
            }
            ForEach(groups, id: \.name) { group in
                SjelGroup(group.name.isEmpty ? nil : group.name.prefix(1).uppercased() + group.name.dropFirst()) {
                    ForEach(group.projects) { project in
                        NavigationLink(value: LibraryPage.project(project.name)) {
                            SjelGroupRow(project.title, systemImage: "folder", value: project.short)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("sjel.project.\(project.name)")
                    }
                }
            }
            if model.answer != nil, groups.isEmpty {
                ContentUnavailableView("Nothing open", systemImage: "checkmark")
            }
        }
        .navigationTitle("Projects")
        .toolbarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refreshIfOld() }
    }
}

extension HomelabProjects.Project {
    /// One short value. What needs the owner comes first.
    var short: String? {
        if needsYou { return "Needs you" }
        guard let tasks, !tasks.isEmpty else { return nil }
        return sjelCount(tasks.count, "task")
    }
}

/// One project: its tasks, then its updates, then its security findings.
struct ProjectPage: View {
    @Environment(\.openURL) private var openURL
    let name: String
    let model: SavedAnswerModel<HomelabProjects>

    var body: some View {
        let project = model.answer?.projects.first { $0.name == name }
        SjelGroupPage(hour: TodayClock.hour) {
            AnswerLine(model: model)
            if let project { content(project) } else if model.answer != nil {
                ContentUnavailableView("Project not found", systemImage: "folder")
            }
        }
        .navigationTitle(project?.title ?? name)
        .toolbarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refreshIfOld() }
    }

    @ViewBuilder private func content(_ project: HomelabProjects.Project) -> some View {
        if let findings = project.findings, findings.count > 0 {
            SjelGroup("Security") {
                ForEach(Array(findings.items.enumerated()), id: \.offset) { FindingRow(finding: $1) }
                if findings.count > findings.items.count { SjelGroupLine("\(findings.count - findings.items.count) more without a name") }
            }
        }
        if let tasks = project.tasks, !tasks.isEmpty {
            SjelGroup("Tasks") {
                ForEach(tasks) { task in
                    Button { openURL(task.url) } label: {
                        SjelGroupRow(task.title, detail: [task.doing ? "Doing" : nil, task.due.map(Self.day)].compactMap(\.self).joined(separator: " · "),
                                     systemImage: task.doing ? "circle.lefthalf.filled" : "circle")
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the note in Obsidian")
                }
            }
        }
        if let updates = project.updates, !updates.isEmpty {
            // What needs the owner first, in the order of the answer.
            SjelGroup("Updates") {
                ForEach(Array((updates.filter(\.needsYou) + updates.filter { !$0.needsYou }).enumerated()), id: \.offset) { _, update in
                    SjelGroupLine("\(update.package) \(update.latest)", detail: [update.needsYou && !update.reason.isEmpty ? update.reason : update.route, "now \(update.current)"].joined(separator: " · "),
                                  systemImage: update.needsYou ? "exclamationmark.circle.fill" : "arrow.triangle.2.circlepath", tint: update.needsYou ? .orange : .accentColor)
                }
            }
        }
        if project.isQuiet { SjelGroup { SjelGroupLine("Nothing open", systemImage: "checkmark") } }
        if !project.isKnown { Text("Not every source of this project answered, so something can be missing.").font(.subheadline).foregroundStyle(SjelText.secondary) }
    }

    /// `2030-05-14` as a short date.
    private static func day(_ text: String) -> String {
        (try? Date(text, strategy: .iso8601.year().month().day()))?.formatted(.dateTime.day().month(.abbreviated)) ?? text
    }
}

private extension HomelabProjects.Project {
    /// Nil means that nobody knows, which is not the same as none.
    var isKnown: Bool { updates != nil && findings != nil && tasks != nil }
    var isQuiet: Bool { updates?.isEmpty ?? true && tasks?.isEmpty ?? true && findings?.count ?? 0 == 0 && isKnown }
}

/// A known problem in a package. It opens its advisory.
private struct FindingRow: View {
    @Environment(\.openURL) private var openURL
    let finding: HomelabFinding
    var showsPlace = false

    var body: some View {
        let detail = [showsPlace ? finding.place : nil, finding.severity, finding.fixedIn.first.map { "fixed in \($0)" } ?? "no fix yet"].compactMap(\.self).joined(separator: " · ")
        let line = SjelGroupLine("\(finding.package) \(finding.version)", detail: detail, systemImage: "exclamationmark.shield.fill", tint: finding.urgent ? .orange : .accentColor)
        if let url = URL(string: finding.url), url.scheme == "https" {
            Button { openURL(url) } label: { HStack { line; SjelChevron() }.contentShape(.rect) }.buttonStyle(.plain)
        } else { line }
    }
}

/// What the owner has to decide, what is fixed with an update, and every finding.
struct SecurityPage: View {
    let model: SavedAnswerModel<HomelabProjects>
    @State private var copied: String?

    var body: some View {
        SjelGroupPage(hour: TodayClock.hour) {
            AnswerLine(model: model)
            if let answer = model.answer {
                if let security = answer.security { content(security) } else {
                    ContentUnavailableView("No security scan", systemImage: "shield.slash", description: Text("The homelab has no result to show."))
                }
                let findings = answer.findings
                if !findings.isEmpty {
                    SjelGroup("Findings") { ForEach(Array(findings.prefix(30).enumerated()), id: \.offset) { FindingRow(finding: $1, showsPlace: true) } }
                }
            }
        }
        .navigationTitle("Security")
        .toolbarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refreshIfOld() }
        .sensoryFeedback(.success, trigger: copied) { _, new in new != nil }
    }

    @ViewBuilder private func content(_ security: HomelabProjects.Security) -> some View {
        if !security.gap.isEmpty { Label(security.gap, systemImage: "exclamationmark.circle").font(.subheadline) }
        if security.count == 0 { SjelGroup { SjelGroupLine("Nothing needs you", systemImage: "checkmark.shield") } }
        if !security.decisions.isEmpty {
            SjelGroup("Decide") {
                ForEach(security.decisions) { one in
                    VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                        SjelGroupLine(one.title, detail: "\(one.target). \(one.why)", systemImage: "exclamationmark.shield.fill", tint: one.urgent ? .orange : .accentColor)
                        if !one.command.isEmpty {
                            Button(copied == one.id ? "Copied" : "Copy Command", systemImage: copied == one.id ? "checkmark" : "doc.on.doc") {
                                UIPasteboard.general.string = one.command
                                copied = one.id
                            }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule).padding(.bottom, SjelSpacing.xs)
                        }
                    }
                }
            }
        }
        if !security.fixes.isEmpty {
            SjelGroup("Update yourself") {
                ForEach(security.fixes) { one in
                    SjelGroupLine("\(one.package) \(one.latest)", detail: one.projects.joined(separator: ", "), systemImage: "arrow.up.circle")
                }
            }
        }
        if security.automatic > 0 { Text("\(sjelCount(security.automatic, "update")) install by themselves.").font(.subheadline).foregroundStyle(SjelText.secondary) }
    }
}
