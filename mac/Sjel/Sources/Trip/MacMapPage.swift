import MapKit
import SjelKit
import SwiftUI

/// The one map. The web page has the better map and every source. Without the homelab the native map opens the saved records.
struct MacWorldMap: View {
    @State private var isNative = SjelPaths.webApp == nil
    /// A record that another page wants to show here.
    @State private var record: String?
    private let books = MacPlan.books

    var body: some View {
        if isNative {
            MacMapPage().toolbar {
                if SjelPaths.webApp != nil { Button("Full Map", systemImage: "map") { isNative = false }.help("Open the map of the homelab") }
            }
        } else {
            SjelWebScreen(server: SjelPaths.webApp, area: .world, record: record) { isNative = true }
                .id(record)
                .onAppear(perform: take)
                .onChange(of: books.chosenOnMap) { take() }
                .toolbar { Button("Offline Map", systemImage: "map.fill") { isNative = true }.help("Open the native map of the saved records") }
        }
    }

    private func take() {
        guard let chosen = books.chosenOnMap else { return }
        books.chosenOnMap = nil
        record = chosen
    }
}

/// The native map for places, trips, films, events and people. The glass list on the left finds a record, the glass card on the right shows it.
struct MacMapPage: View {
    @Environment(\.openURL) private var openURL
    @State private var model: SavedAnswerModel<ExploreSnapshot>
    @State private var privateCopy: ExploreSnapshot?
    @State private var layers: Set<MapLayer>
    @State private var onlyHosts = false
    @State private var peopleProblem: String?
    @State private var year: Int?
    @State private var search = ""
    @State private var path: [String]
    @State private var position: MapCameraPosition = .automatic
    @State private var showsList = true
    private let books = MacPlan.books
    @MainActor private static var shared: SavedAnswerModel<ExploreSnapshot>?

    init() {
        let model = Self.shared ?? SavedAnswerModel(SjelPaths.explore)
        Self.shared = model
        self.init(model)
    }
    /// For a test with invented records.
    init(_ model: SavedAnswerModel<ExploreSnapshot>, path: [String] = [], layers: Set<MapLayer> = MapLayer.standard) {
        _model = State(initialValue: model)
        _path = State(initialValue: path)
        _layers = State(initialValue: layers)
    }

    private var wantsPeople: Bool { layers.contains(.people) }

    var body: some View {
        let copy = privateCopy ?? model.answer
        Group {
            if let copy {
                let results = copy.results(year: year, search: search, layers: layers, onlyHosts: onlyHosts)
                ZStack {
                    ExploreMap(copy: copy, results: results, path: path, position: $position, choose: select).ignoresSafeArea()
                    HStack(alignment: .top, spacing: SjelSpacing.l) {
                        if showsList { finder(copy, results).transition(.move(edge: .leading).combined(with: .opacity)) }
                        Spacer(minLength: 0)
                        if let node = path.last.flatMap({ copy.nodes[$0] }) { card(node, in: copy).transition(.move(edge: .trailing).combined(with: .opacity)) }
                    }
                    .padding(SjelSpacing.l)
                }
                .animation(.smooth, value: path)
                .animation(.smooth, value: showsList)
            } else if model.hasServer, model.problem == nil { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                ContentUnavailableView {
                    Label("Map Unavailable", systemImage: "map")
                } description: { Text(model.hasServer ? "The homelab did not answer." : "This Mac has no address of the web app.") } actions: {
                    if model.hasServer { Button("Try Again") { Task { await model.refresh() } } }
                }
            }
        }
        .toolbar {
            Button("List", systemImage: "sidebar.left") { showsList.toggle() }.help("Show or hide the list")
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }.help("Load the records again")
        }
        .task {
            await model.refreshIfOld()
            openChosen()
        }
        .onChange(of: books.chosenOnMap) { openChosen() }
        .task(id: wantsPeople) { await loadPeople() }
        .onChange(of: copy?.savedAt) { if let id = path.last, copy?.nodes[id] == nil { reset() } }
        .onDisappear(perform: hidePeople)
        .onExitCommand(perform: reset)
    }

    // MARK: Find

    private func finder(_ copy: ExploreSnapshot, _ results: [ExploreSnapshot.Node]) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            HStack(spacing: SjelSpacing.s) {
                Image(systemName: "magnifyingglass").foregroundStyle(SjelText.secondary).accessibilityHidden(true)
                TextField("Search the map", text: $search).textFieldStyle(.plain).onChange(of: search) { reset() }.accessibilityIdentifier("sjel.map.search")
                if !search.isEmpty { Button("Clear", systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(SjelText.secondary) }
                Picker("Year", selection: $year) {
                    Text("All years").tag(Int?.none)
                    ForEach(copy.years, id: \.self) { Text(String($0)).tag(Optional($0)) }
                }
                .labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).fixedSize().onChange(of: year) { reset() }
            }
            .padding(.horizontal, SjelSpacing.m)
            .frame(height: 38)
            .background(.primary.opacity(0.06), in: .capsule)
            layerRow
            if wantsPeople {
                Toggle("Only people I can stay with", isOn: $onlyHosts.animation(.snappy)).toggleStyle(.switch).controlSize(.mini).font(.callout)
                    .padding(.horizontal, SjelSpacing.s).accessibilityIdentifier("sjel.map.hosts")
            }
            if let peopleProblem { Label(peopleProblem, systemImage: "exclamationmark.triangle").font(.footnote) }
            AnswerAge(model: model)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(MapLayer.allCases) { layer in
                        let rows = results.filter { $0.layer == layer }
                        if !rows.isEmpty {
                            Text("\(layer.title) · \(rows.count)").font(.subheadline.weight(.semibold)).foregroundStyle(SjelText.secondary)
                                .padding(.top, SjelSpacing.s).padding(.horizontal, SjelSpacing.s).accessibilityAddTraits(.isHeader)
                            ForEach(rows) { row($0) }
                        }
                    }
                    if results.isEmpty { Text("No matches").foregroundStyle(SjelText.secondary).padding(SjelSpacing.s) }
                }
            }
            .scrollIndicators(.never)
        }
        .padding(SjelSpacing.m)
        .frame(width: 320)
        .frame(maxHeight: .infinity, alignment: .top)
        .sjelGlass(.regular, in: .rect(cornerRadius: SjelRadius.tile, style: .continuous))
    }

    /// Small switches on the glass panel. A chip is glass itself, so it does not stand on this panel.
    private var layerRow: some View {
        HStack(spacing: SjelSpacing.xs) {
            ForEach(MapLayer.allCases) { layer in
                let isOn = layers.contains(layer)
                Button { withAnimation(.snappy) { layers.formSymmetricDifference([layer]) } } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            if layer == .people, wantsPeople, privateCopy == nil { ProgressView().controlSize(.small) } else { Image(systemName: layer.symbol) }
                        }
                        .frame(height: 18)
                        Text(layer.title).font(.caption2.weight(.medium))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .foregroundStyle(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(SjelText.secondary))
                    .background(isOn ? AnyShapeStyle(Color.accentColor.opacity(0.16)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: SjelRadius.inset, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .accessibilityIdentifier("sjel.map.layer.\(layer.rawValue)")
            }
        }
    }

    private func row(_ node: ExploreSnapshot.Node, detail: String? = nil) -> some View {
        let isChosen = path.last == node.id
        return Button { select(node.id) } label: {
            HStack(spacing: SjelSpacing.m) {
                Image(systemName: node.symbol).foregroundStyle(node.tint).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.label).lineLimit(1)
                    Text(detail ?? node.subtitle).font(.caption).foregroundStyle(SjelText.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, SjelSpacing.s).padding(.vertical, 6)
            .background(isChosen ? AnyShapeStyle(Color.accentColor.opacity(0.16)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: SjelRadius.inset, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sjel.map.\(node.kind)")
    }

    // MARK: One record

    private func card(_ node: ExploreSnapshot.Node, in copy: ExploreSnapshot) -> some View {
        let links = copy.connections(node.id)
        return VStack(alignment: .leading, spacing: SjelSpacing.m) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.label).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("sjel.map.title")
                    Text(node.subtitle).font(.callout).foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if path.count > 1 { Button("Previous Record", systemImage: "chevron.backward") { path.removeLast(); position = .automatic }.labelStyle(.iconOnly).buttonStyle(.borderless) }
                Button("Close", systemImage: "xmark", action: reset).labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            HStack(spacing: SjelSpacing.s) {
                if let url = page(of: node) { Button("Open") { openURL(url) }.buttonStyle(.glassProminent) }
                if let point = node.coordinate, !node.isApproximate {
                    Button("Directions", systemImage: "arrow.triangle.turn.up.right.diamond") {
                        let item = MKMapItem(location: CLLocation(latitude: point.latitude, longitude: point.longitude), address: nil)
                        item.name = node.label
                        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeTransit])
                    }
                    .buttonStyle(.glass)
                }
            }
            if !links.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                            if let other = copy.nodes[link.other(node.id)] {
                                row(other, detail: [link.inferred == true ? "Suggested" : nil, link.label, link.when].compactMap { $0 }.joined(separator: " · "))
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 420).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(SjelSpacing.l)
        .frame(width: 300, alignment: .leading)
        .sjelGlass(.regular, in: .rect(cornerRadius: SjelRadius.tile, style: .continuous))
    }

    /// Native where the Mac has the page, else the page of the web app.
    private func page(of node: ExploreSnapshot.Node) -> URL? {
        switch node.kind {
        case "event": SjelRoute.event(node.recordID).url
        case "trip": SjelPaths.tripPage(node.recordID)
        case "place": SjelPaths.webApp?.appending(path: "places/\(node.recordID)")
        case "person": SjelPaths.webApp?.appending(path: "people/\(node.recordID)")
        default: nil
        }
    }

    // MARK: State

    private func select(_ id: String) {
        if let index = path.firstIndex(of: id) { path.removeSubrange((index + 1)...) } else { path.append(id) }
        position = .automatic
    }
    private func reset() { (path, position) = ([], .automatic) }

    private func openChosen() {
        guard let id = books.chosenOnMap, let copy = model.answer else { return }
        books.chosenOnMap = nil
        guard copy.nodes[id] != nil else { return }
        (search, year, path) = ("", nil, [])
        select(id)
    }

    /// People are asked for only by their switch. No file keeps the answer.
    private func loadPeople() async {
        guard wantsPeople else {
            if privateCopy != nil { reset() }
            return privateCopy = nil
        }
        peopleProblem = nil
        do {
            guard let server = SjelPaths.webApp else { throw HomelabFailure.noAccess }
            let fresh = try await ExploreSnapshot.withPeople(server: server)
            if !Task.isCancelled { privateCopy = fresh }
        } catch {
            guard !Task.isCancelled else { return }
            hidePeople()
            peopleProblem = "Could not load people. " + error.localizedDescription
        }
    }
    private func hidePeople() {
        guard wantsPeople else { return }
        layers.remove(.people)
        (onlyHosts, privateCopy) = (false, nil)
        reset()
    }
    private func refresh() async {
        hidePeople()
        await model.refresh()
    }
}

/// Says only when the records are old.
private struct AnswerAge: View {
    let model: SavedAnswerModel<ExploreSnapshot>
    var body: some View {
        if let problem = model.problem, let answer = model.answer {
            Label("From \(answer.savedAt.formatted(.relative(presentation: .named))). \(problem.localizedDescription)", systemImage: "wifi.slash")
                .font(.footnote).foregroundStyle(SjelText.secondary)
        }
    }
}
