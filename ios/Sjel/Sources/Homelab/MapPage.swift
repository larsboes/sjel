import SjelKit
import SwiftUI

/// How projects, tools and packages connect. It shows one of them with its neighbours, and a tap on a neighbour moves on to it.
/// The list has the same links in words, for VoiceOver, the largest text and everything that does not fit around the middle.
struct MapPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var hasVoiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    let model: SavedAnswerModel<HomelabMap>
    /// The web page of the map. Until this device has it, when it fails and in Native Only, the native map stands in.
    let screen: SavedAnswerModel<HomelabMapScreen>
    let open: (LibraryPage) -> Void
    /// The ID of the node in the middle. Without one, the project with the most links is there.
    @State var chosen: String?
    /// Nil follows VoiceOver and the text size.
    @State private var wantsList: Bool?
    @State private var finding = false
    @State private var webFailed = false
    private var isNativeOnly: Bool { ScreenChoice.shared.isNativeOnly }

    var body: some View {
        let map = model.answer, middle = map.flatMap { map in chosen.flatMap(map.node) ?? map.mostLinkedProject }
        let showsList = wantsList ?? (hasVoiceOver || typeSize.isAccessibilitySize)
        Group {
            if let map, let middle {
                let groups = map.neighbours(of: middle.id)
                if showsList {
                    SjelGroupPage(hour: TodayClock.hour) {
                        AnswerLine(model: model)
                        MapCard(node: middle)
                        HomelabMapGroups(groups, move: move)
                    }
                } else if !webFailed, !isNativeOnly, let page = screen.answer {
                    VStack(spacing: SjelSpacing.s) {
                        AnswerLine(model: model).padding(.horizontal, SjelSpacing.l)
                        HomelabMapWebView(screen: page, map: map, chosen: chosen) { id in
                            if let page = map.node(id)?.page { open(page) }
                        } failed: { webFailed = true }
                    }
                } else {
                    VStack(spacing: SjelSpacing.m) {
                        AnswerLine(model: model)
                        HomelabMapCanvas(middle: middle, groups: groups, move: move) { wantsList = true }
                        MapCard(node: middle)
                    }
                    .padding(.horizontal, SjelSpacing.l)
                    .padding(.bottom, SjelSpacing.m)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .sjelBackdrop(hour: TodayClock.hour)
                }
            } else {
                SjelGroupPage(hour: TodayClock.hour) {
                    AnswerLine(model: model)
                    if model.answer != nil {
                        ContentUnavailableView("Nothing on the map", systemImage: "point.3.connected.trianglepath.dotted")
                    } else if model.problem == nil, model.hasServer {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, SjelSpacing.xl)
                    }
                }
            }
        }
        .navigationTitle("Map")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(showsList ? "Show Map" : "Show List", systemImage: showsList ? "point.3.connected.trianglepath.dotted" : "list.bullet") { wantsList = !showsList }
                    .accessibilityIdentifier("sjel.map.list")
                Button("Find", systemImage: "magnifyingglass") { finding = true }
                    .accessibilityIdentifier("sjel.map.find")
            }
        }
        .sheet(isPresented: $finding) {
            if let map { MapFinder(map: map) { move(to: $0) } }
        }
        .sensoryFeedback(.selection, trigger: chosen)
        .task { await model.refreshIfOld() }
        .task(id: isNativeOnly) { if !isNativeOnly { await screen.refreshIfOld() } }
    }

    private func move(to id: String) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.45)) { chosen = id }
    }
}

private extension HomelabMap.Node {
    /// The page of a project or a tool.
    var page: LibraryPage? {
        switch kind {
        case .project: .project(name)
        case .technology: .tool(name)
        case .mac, .package, .other: nil
        }
    }
}

/// What the middle is, and the way to its page.
private struct MapCard: View {
    let node: HomelabMap.Node

    var body: some View {
        SjelGroup {
            if let page = node.page {
                NavigationLink(value: page) { SjelGroupRow(node.label, detail: node.words, systemImage: node.symbol, value: "Open") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sjel.map.open")
            } else {
                SjelGroupLine(node.label, detail: node.words, systemImage: node.symbol)
            }
        }
    }
}

/// Finds a node by name.
private struct MapFinder: View {
    @Environment(\.dismiss) private var dismiss
    let map: HomelabMap
    let choose: (String) -> Void
    @State private var search = ""

    var body: some View {
        NavigationStack {
            SjelGroupPage(hour: TodayClock.hour) {
                HomelabMapResults(map: map, search: search) {
                    choose($0)
                    dismiss()
                }
            }
            .navigationTitle("Find")
            .toolbarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Project, tool or package")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
    }
}
