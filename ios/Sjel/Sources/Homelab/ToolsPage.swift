import SjelKit
import SwiftUI

/// The technologies by area. One opens in place: why it is there, what it replaces and who uses it.
struct ToolsPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: SavedAnswerModel<HomelabTools>
    /// The tool that is open.
    @State var open: String?
    @State private var verdict = ""

    /// The verdicts of the notes, in their order. An empty one shows all.
    private static let verdicts = ["", "adopt", "trial", "assess", "hold"]

    var body: some View {
        let areas = model.answer?.areas(verdict: verdict) ?? []
        ScrollViewReader { scroll in
            SjelGroupPage(hour: TodayClock.hour) {
                AnswerLine(model: model)
                if model.answer?.technologies != nil {
                    ScrollView(.horizontal) {
                        GlassEffectContainer(spacing: SjelSpacing.s) {
                            HStack(spacing: SjelSpacing.s) {
                                ForEach(Self.verdicts, id: \.self) { one in
                                    SjelChip(one.isEmpty ? "All" : one.capitalized, isSelected: verdict == one) { verdict = one }
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden).scrollClipDisabled()
                } else if model.answer == nil, model.problem == nil, model.hasServer {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, SjelSpacing.xl)
                }
                ForEach(areas, id: \.name) { area in
                    SjelGroup(area.name.isEmpty ? nil : area.name) {
                        ForEach(area.technologies) { tool in
                            ToolRow(tool: tool, isOpen: open == tool.name) {
                                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.35)) { open = open == tool.name ? nil : tool.name }
                            }
                            .id(tool.name)
                        }
                    }
                }
                if model.answer != nil, areas.isEmpty { ContentUnavailableView("No tools", systemImage: "wrench.and.screwdriver") }
            }
            // A link or the map asked for one tool. It can stand far below.
            .task(id: model.answer == nil) { if let open, model.answer != nil { scroll.scrollTo(open, anchor: .center) } }
        }
        .navigationTitle("Tools")
        .toolbarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refreshIfOld() }
    }
}

private struct ToolRow: View {
    let tool: HomelabTools.Technology
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Button(action: toggle) {
                HStack(spacing: SjelSpacing.m) {
                    SjelGroupLine(tool.name, detail: tool.use, value: tool.findings.isEmpty ? nil : sjelCount(tool.findings.count, "finding"))
                    SjelFold(isOpen: isOpen)
                }
                .contentShape(.rect)
            }
            .buttonStyle(SjelPress())
            .accessibilityElement(children: .combine)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityIdentifier("sjel.tool.\(tool.name)")
            if isOpen { details.padding(.bottom, SjelSpacing.s).transition(.opacity) }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if !tool.because.isEmpty { Text(tool.because).font(.body) }
            let facts = [
                tool.verdict.isEmpty ? nil : tool.verdict.capitalized + (tool.proposed ? ", not confirmed" : ""),
                tool.insteadOf.isEmpty ? nil : "instead of " + tool.insteadOf.map(\.name).formatted(.list(type: .and)),
            ].compactMap(\.self)
            if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.subheadline).foregroundStyle(SjelText.secondary) }
            ForEach(tool.projects) { project in
                NavigationLink(value: LibraryPage.project(project.name)) {
                    SjelGroupRow(project.name, detail: project.uses.first, systemImage: "folder")
                }
                .buttonStyle(.plain)
            }
            NavigationLink(value: LibraryPage.map("technology:" + tool.name)) {
                Label("Show on Map", systemImage: "point.3.connected.trianglepath.dotted")
            }
            .buttonStyle(.bordered).buttonBorderShape(.capsule)
            .accessibilityIdentifier("sjel.tool.map")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
