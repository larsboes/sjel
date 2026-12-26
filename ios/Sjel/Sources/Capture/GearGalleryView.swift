import QuickLook
import RoomsKit
import RoomsUI
import SjelKit
import SwiftUI

/// The items of the web app as cards. A tap shows what you can do with one item. **Select** moves several to a room or shelf.
struct GearGalleryView: View {
    @Environment(Vault.self) private var vault
    @State private var filter = GearFilter()
    @AppStorage("gearGrouping") private var grouping = GearGrouping.room
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    @State private var previewURL: URL?
    @State private var scanItem: String?
    @State private var editItem: GearItem?
    @State private var cachedShown: [GearItem] = []
    @State private var cachedChoices: [GearFilter.Choice] = []
    @State private var cachedSections: [GearSection] = []

    private static let packing = PackingStore(Vault.packingList)
    private let columns = [GridItem(.adaptive(minimum: 150), spacing: SjelSpacing.m)]

    private var model: GearModel { vault.gear }

    var body: some View {
        let shown = cachedShown
        ScrollView {
            VStack(alignment: .leading, spacing: SjelSpacing.m) {
                GearStatusPicker($filter.status)
                GearNotices(model)

                if !filter.isPacking { GearChips(cachedChoices, kind: $filter.kind) }

                if model.isLoading && model.items.isEmpty {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 160)
                } else if filter.isPacking {
                    PackingView(shown, store: Self.packing) { editItem = $0 }
                } else if shown.isEmpty {
                    ContentUnavailableView("No Matching Items", systemImage: "tshirt",
                                           description: Text("Use Photo & Scan to add items, or change the filters."))
                } else {
                    GearGrid(cachedSections, columns: columns) { card($0) }
                }
            }
            .padding(SjelSpacing.l)
        }
        .sjelBackdrop(hour: TodayClock.hour)
        .environment(\.gearVaultAccess, vault.root)
        .safeAreaBar(edge: .bottom) { bottomBar }
        .navigationTitle(isSelecting ? "\(selection.count) selected" : "Gear")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSelecting)
        .toolbarVisibility(isSelecting ? .hidden : .automatic, for: .tabBar)
        .toolbar { toolbar(shown: shown) }
        .searchable(text: $filter.search, prompt: "Search gear")
        .quickLookPreview($previewURL)
        .navigationDestination(item: $scanItem) { ObjectScanView(item: $0) }
        .sheet(item: $editItem) { item in
            GearDetailsSheet(item, all: model.items) { [model] draft in try await model.change(item, draft.changes(to: item)) }
        }
        .task(id: vault.root) { await model.load() }
        .refreshable { await model.load() }
        .onChange(of: model.items, initial: true) { recomputeDerived() }
        // A hidden item must not move with the visible ones.
        .onChange(of: filter) {
            recomputeDerived()
            selection.formIntersection(cachedShown.map(\.id))
        }
        .onChange(of: grouping) { recomputeDerived() }
    }

    private func recomputeDerived() {
        let items = model.items, places = model.places
        let shown = filter.apply(to: items, places: places)
        cachedShown = shown
        cachedChoices = filter.choices(for: items, places: places)
        cachedSections = filter.status == "wishlist" ? GearSection.wishes(shown) : GearSection.sections(of: shown, by: grouping, places: places)
    }

    @ToolbarContentBuilder private func toolbar(shown: [GearItem]) -> some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { endSelection() } }
            ToolbarItem(placement: .primaryAction) {
                let all = Set(shown.map(\.id))
                Button(selection == all ? "None" : "All") { selection = selection == all ? [] : all }
                    .accessibilityLabel(selection == all ? "Deselect all" : "Select all")
            }
        } else if !filter.isPacking {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Group", systemImage: "rectangle.3.group") {
                    Picker("Group", selection: $grouping) {
                        ForEach(GearGrouping.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                // The wishlist has its own order.
                .disabled(filter.status == "wishlist")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Select") {
                    model.dismissMessage()
                    isSelecting = true
                }
                .disabled(shown.isEmpty)
                .accessibilityIdentifier("sjel.gear.select")
            }
        }
    }

    @ViewBuilder private func card(_ item: GearItem) -> some View {
        if isSelecting {
            Button { selection.formSymmetricDifference([item.id]) } label: { GearCard(item, isSelected: selection.contains(item.id)) }
                .buttonStyle(.plain)
        } else {
            Menu {
                if let model = item.modelURL {
                    Button("View 3D Model", systemImage: "cube.transparent") { previewURL = model }
                }
                Button("Details", systemImage: "info.circle") { editItem = item }
                GearShopLinks(item)
                if let page = Vault.webApp?.appending(path: "gear/\(item.id)") { Link(destination: page) { Label("Open in Web App", systemImage: "safari") } }
                Button("Scan in 3D", systemImage: "arkit") { scanItem = item.name }
                Button("Select", systemImage: "checkmark.circle") {
                    isSelecting = true
                    selection = [item.id]
                }
            } label: {
                GearCard(item)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder private var bottomBar: some View {
        VStack(spacing: SjelSpacing.s) {
            if let message = model.message {
                HStack(spacing: SjelSpacing.m) {
                    Text(message).font(.callout)
                    if model.canUndo {
                        Button("Undo") { Task { await model.undoMove() } }.fontWeight(.semibold).accessibilityIdentifier("sjel.gear.undoMove")
                    }
                    Button("Dismiss", systemImage: "xmark") { model.dismissMessage() }
                        .labelStyle(.iconOnly)
                }
                .padding(.horizontal, SjelSpacing.l)
                .padding(.vertical, SjelSpacing.m)
                .glassEffect(.regular, in: .capsule)
            }
            if isSelecting { GearMoveBar(count: selection.count, places: model.places, move: move) }
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.bottom, model.message != nil || isSelecting ? SjelSpacing.s : 0)
    }

    private func endSelection() {
        isSelecting = false
        selection = []
    }

    private func move(room: String?, shelf: String?) {
        let chosen = model.items.filter { selection.contains($0.id) }
        endSelection()
        Task { await model.move(chosen, room: room, shelf: shelf) }
    }
}
