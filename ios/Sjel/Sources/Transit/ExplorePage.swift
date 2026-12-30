import MapKit
import QuickLook
import SjelKit
import SwiftUI
import UniformTypeIdentifiers

/// The travel map is useful even without map tiles. List and Map share selection and filters.
struct ExplorePage: View {
    let model: SavedAnswerModel<ExploreSnapshot>
    let trips: TripModel
    let tracker: TripTracker
    /// The record that a link or another page named.
    @Binding var chosen: String?
    /// Leads back to the map of the web app. Nil where there is none.
    var openFullMap: (() -> Void)?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.scenePhase) private var phase
    @State private var editing: ExploreSnapshot.Node?
    @State private var reviewing = false
    @State private var privateCopy: ExploreSnapshot?
    @State private var layers = MapLayer.standard
    @State private var onlyHosts = false
    private var wantsPeople: Bool { layers.contains(.people) }
    @State private var peopleProblem: String?
    @State private var listOnly: Bool?
    @State private var year: Int?
    @State private var day: String?
    @State private var search = ""
    @FocusState private var searching: Bool
    @State private var path: [String] = []
    @State private var locator = TransitLocationFetcher()
    @State private var locating = false
    @State private var here: CLLocationCoordinate2D?
    @State private var locationProblem: String?
    @State private var position: MapCameraPosition = .automatic

    private var list: Bool { listOnly ?? (voiceOver || typeSize.isAccessibilitySize || height == .compact) }

    var body: some View {
        let copy = privateCopy ?? model.answer
        VStack(spacing: SjelSpacing.s) {
            if privateCopy == nil { AnswerLine(model: model).padding(.horizontal) }
            if let copy {
                controls(copy)
                if let peopleProblem { warning(peopleProblem) }
                if let locationProblem { warning(locationProblem) }
                let matches = reviewing ? copy.results(year: year, search: search) : copy.results(year: year, search: search, layers: layers, onlyHosts: onlyHosts)
                let films = Set(model.problem == nil && !copy.isOld() ? copy.suggestions.map(\.from) : [])
                let results = reviewing ? matches.filter { films.contains($0.id) } : matches
                let selected = path.last.flatMap { copy.nodes[$0] }
                GeometryReader { frame in
                    VStack(spacing: SjelSpacing.s) {
                        if !list && !searching && (!reviewing || selected != nil) {
                            ExploreMap(copy: copy, results: results, path: path, day: day, here: here, position: $position, choose: select)
                                .frame(height: frame.size.height * 0.53)
                                .clipShape(RoundedRectangle(cornerRadius: SjelRadius.tile, style: .continuous))
                        }
                        ScrollView {
                            if let selected {
                                details(selected, in: copy)
                            } else if reviewing && films.isEmpty {
                                ContentUnavailableView(model.problem == nil && !copy.isOld() ? "No Suggestions" : "Refresh to Review Links", systemImage: "film")
                            } else if results.isEmpty {
                                ContentUnavailableView("No Matches", systemImage: "map", description: Text("Try a different year or search."))
                            } else {
                                rows(results)
                            }
                        }
                        .id(selected?.id)
                        .scrollDismissesKeyboard(.immediately)
                        .refreshable { await refresh() }
                    }
                }
                .padding(.horizontal, SjelSpacing.l)
            } else if model.hasServer && model.problem == nil {
                ProgressView().frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("Map Unavailable", systemImage: "map")
                } actions: {
                    if model.hasServer { Button("Try Again") { Task { await refresh() } } }
                }
            }
        }
        .sjelBackdrop(hour: TodayClock.hour)
        .navigationTitle("Map")
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink { WebAreaPage(area: .explore) } label: { Label("Graph", systemImage: SjelWebArea.explore.symbol) }
                    .accessibilityIdentifier("sjel.map.graph")
                Button(list ? "Show Map" : "Show List", systemImage: list ? "map" : "list.bullet") {
                    searching = false
                    listOnly = !list
                }
                .accessibilityIdentifier("sjel.explore.view")
                .disabled(reviewing && path.isEmpty)
                Menu("Map Options", systemImage: "ellipsis") {
                    if let openFullMap { Button("Open the Full Map", systemImage: "map", action: openFullMap) }
                    if !wantsPeople, let copy, !copy.isOld(), model.problem == nil, !copy.suggestions.isEmpty {
                        let count = copy.suggestions.count
                        Button("Review Film Links (\(count))", systemImage: "film") {
                            search = ""
                            year = nil
                            reset()
                            reviewing = true
                        }
                    }
                    Button("My Location", systemImage: "location") { locating = true }
                        .disabled(locating || copy == nil)
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                }
                .accessibilityIdentifier("sjel.explore.options")
            }
        }
        .sheet(item: $editing) { node in
            ExploreLinks(model: model, id: node.id)
        }
        .task {
            await model.refreshIfOld()
            openChosen()
        }
        .onChange(of: chosen) { openChosen() }
        .task(id: wantsPeople) {
            guard wantsPeople else {
                if privateCopy != nil { reset() }
                privateCopy = nil
                return
            }
            peopleProblem = nil
            do {
                let fresh = try await ExploreSnapshot.withPeople()
                if !Task.isCancelled { privateCopy = fresh }
            } catch {
                guard !Task.isCancelled else { return }
                hidePeople()
                peopleProblem = "Could not load people. " + error.localizedDescription
                if error as? HomelabFailure == .noAccess { await model.refresh() }
            }
        }
        .task(id: locating) {
            guard locating else { return }
            locationProblem = nil
            defer { locating = false }
            do {
                let point = try await locator.requestCurrentCoordinate()
                guard !Task.isCancelled else { return }
                here = point
                reviewing = false
                listOnly = false
                searching = false
                position = .region(MKCoordinateRegion(center: point, latitudinalMeters: 3000, longitudinalMeters: 3000))
            } catch { locationProblem = error.localizedDescription }
        }
        .onChange(of: copy?.savedAt) { _, _ in
            if let id = path.last, copy?.nodes[id] == nil { reset() }
            if let year, copy?.years.contains(year) != true { self.year = nil }
        }
        .onChange(of: phase) { _, phase in if phase == .background { hidePeople() } }
        .onDisappear { hidePeople() }
    }

    @ViewBuilder private func controls(_ copy: ExploreSnapshot) -> some View {
        if reviewing {
            Button("Show All Records", systemImage: "xmark.circle") { reviewing = false; reset() }
                .buttonStyle(.glass)
        }
        HStack(spacing: SjelSpacing.s) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search", text: $search)
                    .focused($searching)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit { searching = false }
                    .onChange(of: search) { _, _ in reset() }
                if !search.isEmpty {
                    Button("Clear", systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly)
                }
            }
            .padding(.horizontal, SjelSpacing.m)
            .frame(minHeight: 44)
            .glassEffect()
            Menu {
                Picker("Year", selection: $year) {
                    Text("All years").tag(Int?.none)
                    ForEach(copy.years, id: \.self) { value in Text(String(value)).tag(Optional(value)) }
                }
            } label: {
                Label(year.map(String.init) ?? "All years", systemImage: "calendar")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.glass)
            .onChange(of: year) { _, _ in reset() }
        }
        .padding(.horizontal, SjelSpacing.l)
        if !reviewing && path.isEmpty {
            MapLayerBar(layers: $layers, onlyHosts: $onlyHosts, isLoadingPeople: wantsPeople && privateCopy == nil).padding(.horizontal, SjelSpacing.l)
        }
    }

    private func rows(_ results: [ExploreSnapshot.Node]) -> some View {
        LazyVStack(alignment: .leading, spacing: SjelSpacing.s) {
            ForEach(["event", "person", "trip", "place", "film", "footage", "destination"], id: \.self) { kind in
                let matches = results.filter { $0.kind == kind }
                if !matches.isEmpty {
                    Section {
                        ForEach(matches) { record in
                            recordButton(record, detail: record.subtitle)
                                .padding(.horizontal, SjelSpacing.m).padding(.vertical, SjelSpacing.xs)
                                .sjelTileSurface()
                        }
                    } header: {
                        let heading = kind == "footage" ? "Film areas" : (kind == "person" ? "People" : kind.capitalized + "s")
                        Text("\(heading) · \(matches.count)")
                            .font(.headline).accessibilityAddTraits(.isHeader)
                    }
                }
            }
        }
        .padding(.vertical, SjelSpacing.s)
    }

    private func details(_ node: ExploreSnapshot.Node, in copy: ExploreSnapshot) -> some View {
        let all = copy.connections(node.id)
        let days = Set(all.filter { $0.relation == "stop" }.compactMap(\.day)).sorted()
        let links = all.filter { day == nil || $0.day == day }
        return VStack(alignment: .leading, spacing: SjelSpacing.s) {
            HStack {
                Text(node.label).font(.title2.bold()).accessibilityAddTraits(.isHeader).accessibilityIdentifier("sjel.explore.title")
                Spacer()
                if path.count > 1 {
                    Button("Previous Record", systemImage: "chevron.backward") { path.removeLast(); refit() }
                        .labelStyle(.iconOnly).buttonStyle(.glass)
                }
                Button("Close Record", systemImage: "xmark", action: reset)
                    .labelStyle(.iconOnly).buttonStyle(.glass)
            }
            Text(node.subtitle).font(.subheadline).foregroundStyle(SjelText.secondary)
            if node.kind == "film" {
                LocalFilmButton()
            } else if node.kind == "trip" {
                HStack {
                    NavigationLink("Open Trip") { TripPage(id: node.recordID, trips: trips, tracker: tracker) }
                    Spacer()
                    if days.count > 1 {
                        Menu(day.map(ExploreSnapshot.label) ?? "All days") {
                            Picker("Day", selection: $day) {
                                Text("All days").tag(String?.none)
                                ForEach(days, id: \.self) { date in Text(ExploreSnapshot.label(day: date)).tag(Optional(date)) }
                            }
                        }
                        .onChange(of: day) { _, _ in position = .automatic }
                    }
                }
                if links.contains(where: { $0.relation == "stop" }) {
                    Text("Numbers show stop order.").font(.caption).foregroundStyle(SjelText.secondary)
                }
            } else if node.kind == "place" {
                NavigationLink("Open Place") { SavedPlacePage(id: node.recordID, store: Vault.records) }
            } else if node.kind == "event" {
                NavigationLink("Open Event") { PlanEventsPage(opens: node.recordID, showsMap: false) }
            }
            if ["film", "place", "trip"].contains(node.kind), !wantsPeople {
                let count = model.problem == nil && !copy.isOld() ? copy.suggestions.count { $0.from == node.id || $0.to == node.id } : 0
                Button(count == 0 ? "Manage Links" : "Review Links (\(count))", systemImage: "link") {
                    editing = node
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("sjel.explore.links")
            }
            if !links.isEmpty {
                SjelGroup("Connections") {
                    ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                        if let other = copy.nodes[link.other(node.id)] {
                            let detail = [link.inferred == true ? "Suggested" : nil, link.label, link.provenance, link.when,
                                          other.kind == "trip" ? other.start : nil].compactMap { $0 }.joined(separator: " · ")
                            recordButton(other, detail: detail)
                        }
                    }
                }
            }
        }
        .padding(.vertical, SjelSpacing.s)
    }

    private func recordButton(_ node: ExploreSnapshot.Node, detail: String) -> some View {
        Button { select(node.id) } label: {
            SjelGroupRow(node.label, detail: detail, systemImage: node.symbol)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sjel.explore.\(node.kind)")
    }

    private func select(_ id: String) {
        searching = false
        if let index = path.firstIndex(of: id) { path.removeSubrange((index + 1)...) }
        else { path.append(id) }
        refit()
    }

    private func refit() {
        day = nil
        here = nil
        position = .automatic
    }

    private func openChosen() {
        guard let id = chosen, let copy = model.answer else { return }
        chosen = nil
        guard copy.nodes[id] != nil else { return }
        search = ""
        (year, reviewing, listOnly) = (nil, false, false)
        path = []
        select(id)
    }

    private func reset() { path = []; refit() }

    private func hidePeople() {
        guard wantsPeople else { return }
        layers.remove(.people)
        onlyHosts = false
        privateCopy = nil
        search = ""
        reset()
    }

    private func refresh() async {
        hidePeople()
        peopleProblem = nil
        await model.refresh()
    }

    private func warning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.subheadline).padding(.horizontal)
    }
}

/// A film stays in Files. Access to the chosen movie lasts only for the preview.
private struct LocalFilmButton: View {
    @State private var choosing = false
    @State private var preview: URL?
    @State private var problem: String?

    var body: some View {
        Button("Choose Movie in Files", systemImage: "play.circle") { choosing = true }
            .buttonStyle(.glass)
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.movie]) { result in
                do {
                    let file = try result.get()
                    guard file.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
                    guard FileManager.default.isReadableFile(atPath: file.path) else {
                        file.stopAccessingSecurityScopedResource()
                        throw CocoaError(.fileReadNoSuchFile)
                    }
                    problem = nil
                    preview = file
                } catch { problem = error.localizedDescription }
            }
            .quickLookPreview($preview)
            .onChange(of: preview) { previous, _ in previous?.stopAccessingSecurityScopedResource() }
        if let problem { Text(problem).font(.subheadline).foregroundStyle(.secondary) }
    }
}
