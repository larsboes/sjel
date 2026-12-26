import AppKit
import RoomsKit
import RoomsUI
import SjelKit
import SwiftUI

/// The choices and values of the details pane.
enum MacGearCatalog {
    private static let usual = [
        "clothing", "footwear", "bags", "tech", "accessories", "sports", "household", "tools", "bathroom", "other"
    ]

    /// The usual categories, then every other one in use. A save must not replace a category that is not in the list.
    static func categories(in items: [GearItem]) -> [String] {
        usual + Set(items.map(\.category)).subtracting(usual).filter { !$0.isEmpty }.sorted()
    }

    /// The new values of an item. A size that is not a number above 0 goes away.
    static func values(
        for item: GearItem, status: String, category: String, brand: String, size: String, color: String,
        widthCM: String, depthCM: String, heightCM: String, room: String? = nil, shelf: String? = nil
    ) throws -> [String: RecordValue] {
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        func number(_ text: String) -> String { Int(trimmed(text)).flatMap { $0 > 0 ? String($0) : nil } ?? "" }
        func shown(_ value: Int?) -> String { value.map(String.init) ?? "" }
        var values = try item.placing(room: room, shelf: shelf)
        for (field, before, after) in [
            ("status", item.status, status), ("category", item.category, category), ("brand", item.brand, trimmed(brand)),
            ("size", item.size, trimmed(size)), ("color", item.color, trimmed(color)), ("width_cm", shown(item.widthCM), number(widthCM)),
            ("depth_cm", shown(item.depthCM), number(depthCM)), ("height_cm", shown(item.heightCM), number(heightCM)),
        ] where before != after { values[field] = .text(after) }
        return values
    }
}

/// The items of the web app as cards. One selected item shows its details. Several show the move bar.
struct MacGearGalleryView: View {
    @State private var model = GearModel(SjelPaths.records, read: SjelPaths.gear)
    @State private var filter = GearFilter()
    @FocusState private var searchFocused: Bool
    @AppStorage("gearGrouping") private var grouping = GearGrouping.room
    @State private var selection: Set<String> = []
    /// The start of a ⇧-click range.
    @State private var anchor: String?
    @State private var editItem: GearItem?

    private static let packing = PackingStore(SjelPaths.packingList)
    private let columns = [GridItem(.adaptive(minimum: 155, maximum: 230), spacing: SjelSpacing.m)]

    private var selectedItem: GearItem? {
        selection.count == 1 ? items.first { selection.contains($0.id) } : nil
    }

    private var items: [GearItem] { model.items }
    private var places: GearPlaces { model.places }

    var body: some View {
        let shown = filter.apply(to: items, places: places)
        let sections = filter.status == "wishlist" ? GearSection.wishes(shown) : GearSection.sections(of: shown, by: grouping, places: places)
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                filterBar(shown: shown.count)
                GearNotices(model).padding(.horizontal, SjelSpacing.l)
                if model.isLoading && items.isEmpty {
                    ProgressView("Loading Gear…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filter.isPacking {
                    ScrollView { PackingView(shown, store: Self.packing) { editItem = $0 }.padding(SjelSpacing.l) }
                } else if shown.isEmpty {
                    ContentUnavailableView(
                        "No Matching Items",
                        systemImage: "tshirt",
                        description: Text("Add items with Batch Capture on iPhone, or change the filters.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        GearGrid(sections, columns: columns) { item in card(item, in: sections) }
                            .padding(SjelSpacing.l)
                    }
                }
            }
            .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { bottomBar.padding(.bottom, SjelSpacing.l) }

            if let selectedItem {
                Divider()
                MacGearInspectorPane(
                    item: selectedItem,
                    categories: MacGearCatalog.categories(in: items),
                    places: places,
                    onClose: clearSelection,
                    onDetails: { editItem = selectedItem },
                    save: { try await model.change(selectedItem, $0) }
                )
                .frame(width: 330)
            }
        }
        .background(SjelSurface.canvas)
        .toolbar {
            Button("Reload Gear", systemImage: "arrow.clockwise") { Task { await model.load() } }
                .help("Get the newest items from the web app")
        }
        .sheet(item: $editItem) { item in
            GearDetailsSheet(item, all: items) { try await model.change(item, $0.changes(to: item)) }
        }
        .task { await model.load() }
        .onChange(of: ItemRebuildModel.shared.storedCount) { Task { await model.load() } }
        // A hidden item must not move with the visible ones.
        .onChange(of: filter) {
            if filter.isPacking { clearSelection() }
            if selection.count > 1 { selection.formIntersection(filter.apply(to: items, places: places).map(\.id)) }
        }
    }

    private func filterBar(shown: Int) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            HStack(spacing: SjelSpacing.m) {
                TextField("Search gear", text: $filter.search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 280)
                    .focused($searchFocused)
                    .accessibilityIdentifier("sjel.gear.searchField")
                    .background {
                        Button("Search Gear") { searchFocused = true }
                            .keyboardShortcut("f", modifiers: .command)
                            .opacity(0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }

                GearStatusPicker($filter.status)
                    .labelsHidden()
                    .frame(width: 260)

                Spacer()

                Text("\(shown) of \(items.count)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(SjelText.secondary)

                Picker("Group", selection: $grouping) {
                    ForEach(GearGrouping.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                // The wishlist and the packing list have their own order.
                .disabled(filter.isPacking || filter.status == "wishlist")
                .help("Room uses the room, the shelf and the linked scan of each item")
                .accessibilityIdentifier("sjel.gear.grouping")
            }

            if !filter.isPacking { GearChips(filter.choices(for: items, places: places), kind: $filter.kind) }
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.m)
    }

    private func card(_ item: GearItem, in sections: [GearSection]) -> some View {
        let isSelected = selection.contains(item.id)
        return Button { click(item, in: sections) } label: { GearCard(item, isSelected: isSelected) }
            .buttonStyle(.plain)
            .help("⌘-click or ⇧-click to select several items")
            .contextMenu {
                Button(isSelected ? "Remove from Selection" : "Add to Selection") { toggle(item) }
                Button("Packing & Wish…") { editItem = item }
                GearShopLinks(item)
                GearFileButtons(item)
            }
    }

    @ViewBuilder private var bottomBar: some View {
        if selection.count > 1 {
            VStack(spacing: SjelSpacing.s) {
                if let message = model.message { Text(message).font(.callout).padding(SjelSpacing.s).sjelCardSurface() }
                HStack(spacing: SjelSpacing.m) {
                    Text("\(selection.count) selected").font(.callout.weight(.semibold))
                    GearMoveBar(count: selection.count, places: places, move: move)
                    Button("Cancel") { clearSelection() }
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, SjelSpacing.l)
                .padding(.vertical, SjelSpacing.s)
                .background(barFill)
            }
        } else if let message = model.message {
            HStack(spacing: SjelSpacing.m) {
                Text(message).font(.callout)
                if model.canUndo {
                    Button("Undo") { Task { await model.undoMove() } }
                        .keyboardShortcut("z", modifiers: .command)
                        .accessibilityIdentifier("sjel.gear.undoMove")
                }
                Button("Dismiss", systemImage: "xmark") { model.dismissMessage() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, SjelSpacing.l)
            .padding(.vertical, SjelSpacing.s)
            .background(barFill)
        }
    }

    /// Opaque, because the bar floats over the text of the cards.
    private var barFill: some View {
        Capsule().fill(SjelSurface.card).strokeBorder(SjelSurface.border).shadow(color: .black.opacity(0.25), radius: 12, y: 4)
    }

    // MARK: Selection

    private func click(_ item: GearItem, in sections: [GearSection]) {
        let keys = NSEvent.modifierFlags
        if keys.contains(.command) { return toggle(item) }
        let order = sections.flatMap { $0.groups.flatMap(\.items) }.map(\.id)
        if keys.contains(.shift), let anchor, let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: item.id) {
            selection = Set(order[min(from, to)...max(from, to)])
            return
        }
        select(item)
    }

    private func toggle(_ item: GearItem) {
        selection.formSymmetricDifference([item.id])
        anchor = item.id
    }

    private func select(_ item: GearItem) {
        selection = [item.id]
        anchor = item.id
    }

    private func clearSelection() {
        selection = []
        anchor = nil
    }

    // MARK: Move

    private func move(room: String?, shelf: String?) {
        let chosen = items.filter { selection.contains($0.id) }
        Task { if await model.move(chosen, room: room, shelf: shelf) { clearSelection() } }
    }
}

/// Separate subview so inline editor `@State` changes never re-evaluate the gallery's filtering and sectioning.
private struct MacGearInspectorPane: View {
    let item: GearItem
    let categories: [String]
    let places: GearPlaces
    let onClose: () -> Void
    let onDetails: () -> Void
    let save: ([String: RecordValue]) async throws -> RecordStore.Outcome

    @State private var editStatus = "owned"
    @State private var editCategory = "clothing"
    @State private var editBrand = ""
    @State private var editSize = ""
    @State private var editColor = ""
    @State private var editWidth = ""
    @State private var editDepth = ""
    @State private var editHeight = ""
    @State private var editRoom = ""
    @State private var editShelf = ""
    @State private var saveStatus: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(item.name)
                        .font(.headline)
                        .lineLimit(2)
                    Spacer()
                    Button("Close Details", systemImage: "xmark.circle.fill", action: onClose)
                        .labelStyle(.iconOnly)
                        .foregroundStyle(SjelText.secondary)
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                }

                if let modelURL = item.modelURL {
                    Room3DViewer(modelURL: modelURL)
                        .frame(height: 190)
                        .clipShape(RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                } else if item.photoURL != nil {
                    GearThumbnail(item: item, maxPixelSize: 800, contentMode: .fit)
                        .frame(maxHeight: 190)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                }

                ItemRebuildSection(itemName: item.name)

                Group {
                    Picker("Status", selection: $editStatus) {
                        Text("Owned").tag("owned")
                        Text("Wishlist").tag("wishlist")
                        Text("Retired").tag("retired")
                    }
                    .pickerStyle(.segmented)

                    Picker("Category", selection: $editCategory) {
                        ForEach(categories, id: \.self) { cat in
                            Text(cat.capitalized).tag(cat)
                        }
                    }

                    labeledField("Brand", text: $editBrand)
                    HStack(spacing: 8) {
                        labeledField("Size", text: $editSize)
                        labeledField("Color", text: $editColor)
                    }

                    Text("Dimensions (cm)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(SjelText.secondary)
                    HStack(spacing: 6) {
                        labeledField("W", text: $editWidth)
                        labeledField("D", text: $editDepth)
                        labeledField("H", text: $editHeight)
                    }

                    HStack(spacing: 8) {
                        labeledField("Room", text: $editRoom)
                            .textInputSuggestions { suggestions(places.rooms, for: editRoom) }
                        labeledField("Shelf or box", text: $editShelf)
                            .textInputSuggestions { suggestions(places.shelves, for: editShelf) }
                    }
                }

                HStack(spacing: 8) {
                    Button("Save Changes", action: store)
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)

                    Button("Packing & Wish…", action: onDetails)
                        .buttonStyle(.glass)
                        .controlSize(.small)

                    GearFileButtons(item)
                        .buttonStyle(.glass)
                        .controlSize(.small)
                }

                if let saveStatus {
                    Text(saveStatus)
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                }
            }
            .padding(SjelSpacing.l)
        }
        .onChange(of: item, initial: true) { old, next in
            loadFields(from: next)
            // A save reloads the same item. Its message stays.
            if old.id != next.id { saveStatus = nil }
        }
    }

    /// Names already in use, so one room keeps one spelling.
    private func suggestions(_ names: [String], for text: String) -> some View {
        let known = names.filter { $0 != text && (text.isEmpty || $0.localizedCaseInsensitiveContains(text)) }
        return ForEach(known, id: \.self) { Text($0).textInputCompletion($0) }
    }

    private func labeledField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.footnote).foregroundStyle(SjelText.secondary)
            TextField(label, text: text)
                .textFieldStyle(.roundedBorder)
                .font(.callout)
        }
    }

    private func loadFields(from item: GearItem) {
        editStatus = item.status.isEmpty ? "owned" : item.status
        editCategory = item.category.isEmpty ? "other" : item.category
        editBrand = item.brand
        editSize = item.size
        editColor = item.color
        editWidth = item.widthCM.map(String.init) ?? ""
        editDepth = item.depthCM.map(String.init) ?? ""
        editHeight = item.heightCM.map(String.init) ?? ""
        editRoom = item.location
        editShelf = item.container
    }

    private func store() {
        Task {
            do {
                let values = try MacGearCatalog.values(
                    for: item, status: editStatus, category: editCategory, brand: editBrand, size: editSize, color: editColor,
                    widthCM: editWidth, depthCM: editDepth, heightCM: editHeight, room: editRoom, shelf: editShelf)
                saveStatus = values.isEmpty ? "Nothing changed." : try await save(values) == .waiting ? "Saved on this Mac." : "Saved."
            } catch {
                saveStatus = error.localizedDescription
            }
        }
    }
}

/// The page of the item in the web app, and its photos and scans in Finder.
private struct GearFileButtons: View {
    let item: GearItem
    init(_ item: GearItem) { self.item = item }

    var body: some View {
        if let page = SjelPaths.webApp?.appending(path: "gear/\(item.id)") { Link("Open in Web App", destination: page) }
        if let file = item.photoURL ?? item.modelURL {
            Button("Show Files in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
    }
}
