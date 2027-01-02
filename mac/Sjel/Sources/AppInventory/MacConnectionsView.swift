import SjelKit
import SwiftUI

/// How projects, tools and packages connect, from the homelab with a copy on this Mac. One of them is in the middle, and a click on a
/// neighbour moves on to it. The same links stand beside it in words.
struct MacConnectionsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: SavedAnswerModel<HomelabMap>
    /// The web page of the map. Until this Mac has it, when it fails and in Native Only, the native map stands in.
    var screen: SavedAnswerModel<HomelabMapScreen>?
    /// The text in the search field of the page.
    let search: String
    let open: (SjelRoute) -> Void
    /// The ID of the node in the middle. Without one, the project with the most links is there.
    @State var chosen: String?
    /// The search that was answered with a click.
    @State private var answered = ""
    @State private var webFailed = false
    private var isNativeOnly: Bool { ScreenChoice.shared.isNativeOnly }
    @State private var isWide = true

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            AnswerLine(model: model)
            if let map = model.answer {
                if !search.isEmpty, search != answered {
                    HomelabMapResults(map: map, search: search) { answered = search; move(to: $0) }
                } else if !webFailed, !isNativeOnly, let page = screen?.answer {
                    HomelabMapWebView(screen: page, map: map, chosen: chosen) { id in
                        if let route = map.node(id)?.route { open(route) }
                    } failed: { webFailed = true }
                    .frame(height: 680)
                    .clipShape(.rect(cornerRadius: SjelRadius.card))
                } else if let middle = chosen.flatMap(map.node) ?? map.mostLinkedProject {
                    connections(map, middle)
                } else {
                    ContentUnavailableView("Nothing on the map", systemImage: "point.3.connected.trianglepath.dotted")
                }
            } else if model.problem == nil, model.hasServer {
                ProgressView("Reading the map…").controlSize(.small)
            }
        }
        .task { await model.refreshIfOld() }
        .task(id: isNativeOnly) { if !isNativeOnly { await screen?.refreshIfOld() } }
    }

    private func connections(_ map: HomelabMap, _ middle: HomelabMap.Node) -> some View {
        let groups = map.neighbours(of: middle.id)
        return Group {
            if isWide {
                HStack(alignment: .top, spacing: SjelSpacing.l) {
                    canvas(middle, groups).frame(minWidth: 460)
                    VStack(alignment: .leading, spacing: SjelSpacing.m) { HomelabMapGroups(groups, move: move) }.frame(width: 300)
                }
            } else {
                VStack(alignment: .leading, spacing: SjelSpacing.m) {
                    canvas(middle, groups)
                    HomelabMapGroups(groups, move: move)
                }
            }
        }
        // Build one map canvas instead of measuring two copies inside ViewThatFits during resize.
        .onGeometryChange(for: Bool.self) { $0.size.width >= 460 + 300 + SjelSpacing.l } action: { isWide = $0 }
    }

    private func canvas(_ middle: HomelabMap.Node, _ groups: [HomelabMap.NeighbourGroup]) -> some View {
        VStack(spacing: SjelSpacing.m) {
            HomelabMapCanvas(middle: middle, groups: groups, move: move).frame(height: 400)
            SjelGroup {
                if let route = middle.route {
                    Button { open(route) } label: { SjelGroupRow(middle.label, detail: middle.words, systemImage: middle.symbol, value: "Open") }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("sjel.map.open")
                } else {
                    SjelGroupLine(middle.label, detail: middle.words, systemImage: middle.symbol)
                }
            }
        }
    }

    private func move(to id: String) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.45)) { chosen = id }
    }
}

extension HomelabMap.Node {
    /// The page of a project or a technology on the Mac.
    var route: SjelRoute? {
        switch kind {
        case .project: .project(name)
        case .technology: .technology(name)
        case .mac, .package, .other: nil
        }
    }
}
