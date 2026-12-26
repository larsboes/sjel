import RoomsKit
import SjelKit
import SwiftUI

/// All, Owned, Wishlist and Packing.
public struct GearStatusPicker: View {
    @Binding var status: String
    public init(_ status: Binding<String>) { _status = status }

    public var body: some View {
        Picker("Status", selection: $status) {
            Text("All").tag("all")
            Text("Owned").tag("owned")
            Text("Wishlist").tag("wishlist")
            Text("Packing").tag("packing")
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("sjel.gear.status")
    }
}

/// The packing list: chips for the kinds of trip, the weight, and a tick for each item. The caller adds the scroll view.
public struct PackingView: View {
    let items: [GearItem]
    let edit: (GearItem) -> Void
    private let store: PackingStore
    @State private var list = PackingList()
    @State private var problem: String?
    @State private var isLoaded = false
    @Environment(\.scenePhase) private var scenePhase

    /// `items` are the packable items that the search finds.
    public init(_ items: [GearItem], store: PackingStore, edit: @escaping (GearItem) -> Void) {
        self.items = items
        self.store = store
        self.edit = edit
    }

    public var body: some View {
        let shown = list.items(from: items)
        let types = Set(PackingList.types(in: items)).union(list.types).sorted()
        LazyVStack(alignment: .leading, spacing: SjelSpacing.m) {
            ScrollView(.horizontal) {
                HStack(spacing: SjelSpacing.s) {
                    SjelChip("Every Trip", isSelected: list.types.isEmpty) { change { $0.types = [] } }
                    ForEach(types, id: \.self) { type in
                        SjelChip(type.capitalized, isSelected: list.types.contains(type)) {
                            change { list in
                                if list.types.contains(type) { list.types.removeAll { $0 == type } } else { list.types.append(type) }
                            }
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            #if os(iOS)
            .scrollClipDisabled()
            #endif

            HStack(alignment: .firstTextBaseline) {
                Text(summary(shown)).font(.callout).foregroundStyle(SjelText.secondary).accessibilityIdentifier("sjel.packing.summary")
                Spacer()
                Button("Untick All") { change { $0.packed = [] } }
                    .disabled(list.packed.isEmpty)
                    .accessibilityIdentifier("sjel.packing.clear")
            }
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }

            if shown.isEmpty {
                ContentUnavailableView("Nothing to Pack", systemImage: "suitcase",
                                       description: Text("Set Packing in the details of an item, or choose another kind of trip."))
            }
            ForEach(list.sections(from: items)) { section in
                VStack(alignment: .leading, spacing: 0) {
                    Text(section.title).font(.headline).accessibilityAddTraits(.isHeader).padding(.bottom, SjelSpacing.xs)
                    ForEach(section.groups.flatMap(\.items)) { row($0) }
                }
                .padding(SjelSpacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .sjelCardSurface()
            }
        }
        .disabled(!isLoaded)
        .task { await load() }
        // The other device can have changed the list.
        .onChange(of: scenePhase) { if scenePhase == .active { Task { await load() } } }
    }

    private func row(_ item: GearItem) -> some View {
        let isPacked = list.packed.contains(item.name)
        return HStack(spacing: SjelSpacing.m) {
            Button {
                change { list in
                    if isPacked { list.packed.removeAll { $0 == item.name } } else if !list.packed.contains(item.name) { list.packed.append(item.name) }
                }
            } label: {
                HStack(spacing: SjelSpacing.m) {
                    Image(systemName: isPacked ? "checkmark.circle.fill" : "circle").font(.title3)
                        .foregroundStyle(isPacked ? AnyShapeStyle(.tint) : AnyShapeStyle(SjelText.secondary))
                    Text(item.name).foregroundStyle(isPacked ? AnyShapeStyle(SjelText.secondary) : AnyShapeStyle(.primary)).multilineTextAlignment(.leading)
                    Spacer()
                    if let grams = item.details.weightG, grams > 0 {
                        Text("\(grams) g").font(.footnote.monospacedDigit()).foregroundStyle(SjelText.secondary)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isPacked ? .isSelected : [])
            Button("Edit \(item.name)", systemImage: "info.circle") { edit(item) }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
    }

    private func summary(_ shown: [GearItem]) -> String {
        let weight = list.weight(of: shown)
        func kilograms(_ grams: Int) -> String { (Double(grams) / 1000).formatted(.number.precision(.fractionLength(1))) + " kg" }
        var parts = ["\(shown.count { list.packed.contains($0.name) }) of \(shown.count) packed"]
        if weight.bagG > 0 { parts.append("\(kilograms(weight.bagG)) in bags") }
        if weight.wornG > 0 { parts.append("\(kilograms(weight.wornG)) worn") }
        if weight.unknown > 0 { parts.append("\(weight.unknown) without a weight") }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        do {
            list = try await store.read()
            problem = nil
            isLoaded = true
        } catch { problem = error.localizedDescription }
    }

    /// Shows the change at once and saves it behind the scenes. A failed save shows the saved list again.
    private func change(_ change: @escaping @Sendable (inout PackingList) -> Void) {
        change(&list)
        Task {
            do { try await store.update(change) } catch {
                await load()
                problem = "Not saved. \(error.localizedDescription)"
            }
        }
    }
}

/// The packing and wish fields of one item.
public struct GearDetailsSheet: View {
    let item: GearItem
    let types: [String]
    let save: (GearDraft) async throws -> Void
    @State private var draft: GearDraft
    @State private var problem: String?
    @State private var isSaving = false
    @Environment(\.dismiss) private var dismiss

    public init(_ item: GearItem, all: [GearItem], save: @escaping (GearDraft) async throws -> Void) {
        self.item = item
        types = Set(all.flatMap(\.details.tripTypes)).union(["all"]).sorted()
        self.save = save
        _draft = State(initialValue: GearDraft(item))
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Status", selection: $draft.status) { choices(["owned", "wishlist", "retired"], current: item.status) }
                }
                Section("Wish") {
                    field("Decision", $draft.decision)
                    field("Next step", $draft.nextStep)
                    field("Buy next, 1 is first", $draft.priority)
                    field("Shop link", $draft.shop)
                    field("Compare link", $draft.compare)
                }
                Section("Packing") {
                    Picker("Packs", selection: $draft.packable) { choices(GearDraft.packableChoices, current: item.details.packable) }
                    Picker("Goes in", selection: $draft.packLocation) { choices(GearDraft.locationChoices, current: item.details.packLocation) }
                    field("Weight in grams", $draft.weight)
                    ForEach(types, id: \.self) { type in
                        Toggle(type == "all" ? "Every trip" : type.capitalized, isOn: Binding(
                            get: { draft.tripTypes.contains(type) },
                            set: { if $0 { draft.tripTypes.insert(type) } else { draft.tripTypes.remove(type) } }))
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .navigationTitle(item.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: store).disabled(isSaving || draft == GearDraft(item)).accessibilityIdentifier("sjel.gear.saveDetails")
                }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 620)
        #endif
    }

    /// A filled text field in an iPhone form does not show its title.
    private func field(_ title: String, _ text: Binding<String>) -> some View {
        LabeledContent(title) { TextField(title, text: text, prompt: Text("Not set")).labelsHidden().multilineTextAlignment(.trailing) }
    }

    /// A value that is not in the list stays a choice, so a save does not lose it.
    private func choices(_ names: [String], current: String) -> some View {
        ForEach(names.contains(current) ? names : names + [current], id: \.self) { Text($0.isEmpty ? "Not set" : $0.capitalized).tag($0) }
    }

    private func store() {
        isSaving = true
        Task {
            do {
                try await save(draft)
                dismiss()
            } catch { problem = error.localizedDescription }
            isSaving = false
        }
    }
}

/// The shop links of a wish, for a menu.
public struct GearShopLinks: View {
    let details: GearDetails
    public init(_ item: GearItem) { details = item.details }

    public var body: some View {
        if let url = details.shopURL { Link(destination: url) { Label("Open Shop", systemImage: "cart") } }
        if let url = details.compareURL { Link(destination: url) { Label("Compare Prices", systemImage: "eurosign.circle") } }
    }
}
