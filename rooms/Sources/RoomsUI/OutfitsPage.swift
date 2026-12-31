import RoomsKit
import SjelKit
import SwiftUI

/// Sets of clothes for the iPhone and the Mac: one for today, the planned ones and the saved ones.
public struct OutfitsPage: View {
    @AppStorage("sjel.outfits.rain") private var rain = false
    @State private var warmth = OutfitAdvisor.Warmth.usual(.now)
    @State private var turn = 0
    @State private var composing: Composition?
    let gear: GearModel
    let book: RecordBook
    let hour: Int
    let photograph: (([GearItem]) -> Void)?

    struct Composition: Identifiable {
        let id = UUID()
        var outfit: Outfit?
        var pieces: [GearItem] = []
    }

    /// - Parameter photograph: takes photos of these pieces. Nil where the device has no camera for it.
    public init(gear: GearModel, book: RecordBook, hour: Int, photograph: (([GearItem]) -> Void)? = nil) {
        (self.gear, self.book, self.hour, self.photograph) = (gear, book, hour, photograph)
    }

    public var body: some View {
        let items = Dictionary(gear.items.map { ($0.id, $0) }) { first, _ in first }
        let outfits = book.records.map { Outfit($0, items: items) }
        let advisor = OutfitAdvisor(gear.items, outfits: outfits)
        let today = Calendar.current.startOfDay(for: .now)
        let planned = outfits.filter { $0.planned.map { $0 >= today } ?? false }.sorted { $0.planned! < $1.planned! }
        let saved = outfits.filter { outfit in !planned.contains { $0.id == outfit.id } }.sorted { ($0.worn.first ?? .distantPast, $0.name) < ($1.worn.first ?? .distantPast, $1.name) }
        SjelGroupPage(hour: hour) {
            if let now = planned.first(where: { $0.planned == today }) { hero(now) } else { suggestion(advisor) }
            grid(planned.filter { $0.planned != today }, title: "Planned")
            grid(saved, title: "Saved")
            if let photograph { missingPhotos(Outfit.withoutPhoto(gear.items, outfits: outfits), photograph) }
        }
        .refreshable { await load() }
        .safeAreaBar(edge: .bottom) { RecordBookBar(book).frame(maxWidth: 720) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Outfit", systemImage: "plus") { composing = Composition() }.disabled(!book.isEditable || !advisor.isPossible).accessibilityIdentifier("sjel.outfits.new")
            }
        }
        .sheet(item: $composing) { OutfitComposer(advisor: advisor, book: book, hour: hour, start: $0) }
        .task { await load() }
        .navigationTitle("Outfits")
    }

    private func load() async {
        await gear.load()
        await book.open()
    }

    // MARK: Today

    private func hero(_ outfit: Outfit) -> some View {
        panel("Today", outfit.name, pieces: outfit.pieces, reasons: [outfit.occasion.capitalized].filter { !$0.isEmpty }) {
            Button("Wear It", systemImage: "checkmark") { wear(outfit) }.buttonStyle(.glassProminent).accessibilityIdentifier("sjel.outfits.wear")
            Button("Change", systemImage: "slider.horizontal.3") { composing = Composition(outfit: outfit, pieces: outfit.pieces) }.buttonStyle(.glass)
        }
    }

    @ViewBuilder private func suggestion(_ advisor: OutfitAdvisor) -> some View {
        if let found = advisor.suggest(warmth, rain: rain, turn: turn) {
            VStack(alignment: .leading, spacing: SjelSpacing.m) {
                ScrollView(.horizontal) {
                    GlassEffectContainer {
                        HStack(spacing: SjelSpacing.s) {
                            ForEach(OutfitAdvisor.Warmth.allCases) { one in SjelChip(one.title, systemImage: one.symbol, isSelected: warmth == one) { (warmth, turn) = (one, 0) } }
                            SjelChip("Rain", systemImage: "cloud.rain", isSelected: rain) { rain.toggle(); turn = 0 }
                        }
                    }
                }
                .scrollIndicators(.hidden).scrollClipDisabled()
                panel("Idea for today", nil, pieces: found.pieces, reasons: found.reasons) {
                    Button("Use It", systemImage: "checkmark") { composing = Composition(pieces: found.pieces) }.buttonStyle(.glassProminent).disabled(!book.isEditable).accessibilityIdentifier("sjel.outfits.use")
                    Button("Another", systemImage: "arrow.triangle.2.circlepath") { withAnimation(.smooth) { turn += 1 } }.buttonStyle(.glass).accessibilityIdentifier("sjel.outfits.another")
                }
            }
        } else if gear.isLoading || !book.isLoaded {
            ProgressView().frame(maxWidth: .infinity, minHeight: 200)
        } else {
            ContentUnavailableView("Not Enough Clothes Yet", systemImage: "tshirt", description: Text("Gear needs at least one top, one pair of trousers and shoes."))
        }
    }

    private func panel(_ title: String, _ name: String?, pieces: [GearItem], reasons: [String], @ViewBuilder actions: () -> some View) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: SjelSpacing.xl) {
                OutfitFigure(pieces: pieces).frame(width: 280, height: 360)
                words(title, name, pieces: pieces, reasons: reasons, actions: actions).frame(minWidth: 240, maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                OutfitFigure(pieces: pieces).frame(height: 340).frame(maxWidth: .infinity)
                words(title, name, pieces: pieces, reasons: reasons, actions: actions)
            }
        }
        .padding(SjelSpacing.l)
        .sjelTileSurface()
    }

    private func words(_ title: String, _ name: String?, pieces: [GearItem], reasons: [String], @ViewBuilder actions: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                Text(name == nil ? title : "\(title) · \(name!)").font(.title3.weight(.semibold))
                if !reasons.isEmpty { Text(reasons.joined(separator: " · ")).font(.callout).foregroundStyle(SjelText.secondary) }
            }
            Text(pieces.map(\.name).joined(separator: ", ")).font(.callout).fixedSize(horizontal: false, vertical: true)
            GlassEffectContainer { HStack(spacing: SjelSpacing.s) { actions() } }
        }
    }

    @ViewBuilder private func missingPhotos(_ pieces: [GearItem], _ photograph: @escaping ([GearItem]) -> Void) -> some View {
        if !pieces.isEmpty {
            Button { photograph(pieces) } label: {
                SjelRow(sjelCount(pieces.count, "piece") + " without a photo", detail: "Take one after the other. The background goes away by itself.", systemImage: "camera")
                    .padding(SjelSpacing.l)
                    .sjelTileSurface()
            }
            .buttonStyle(SjelPress())
            .accessibilityIdentifier("sjel.outfits.photos")
        }
    }

    // MARK: Saved

    @ViewBuilder private func grid(_ outfits: [Outfit], title: String) -> some View {
        if !outfits.isEmpty {
            VStack(alignment: .leading, spacing: SjelSpacing.s) {
                Text(title).font(.title3.weight(.semibold)).padding(.horizontal, SjelSpacing.xs).accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: SjelSpacing.m)], spacing: SjelSpacing.m) {
                    ForEach(outfits) { card($0) }
                }
            }
        }
    }

    private func card(_ outfit: Outfit) -> some View {
        Button { composing = Composition(outfit: outfit, pieces: outfit.pieces) } label: {
            VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                OutfitFigure(pieces: outfit.pieces).frame(height: 190).frame(maxWidth: .infinity)
                Text(outfit.name).font(.callout.weight(.semibold)).lineLimit(1)
                Text(detail(outfit)).font(.footnote).foregroundStyle(SjelText.secondary).lineLimit(1)
            }
            .padding(SjelSpacing.m)
            .sjelTileSurface()
        }
        .buttonStyle(SjelPress())
        .contextMenu {
            Button("Wear Today", systemImage: "checkmark") { wear(outfit) }
            Button("Plan for Tomorrow", systemImage: "calendar") {
                let day = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now))!
                Task { await book.save(outfit.record, values: ["planned": .text(PlanDate.text(day: day))], done: "Tomorrow: \(outfit.name)") }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { Task { await book.delete(outfit.record) } }
        }
        .accessibilityIdentifier("sjel.outfits.outfit")
    }

    private func detail(_ outfit: Outfit) -> String {
        if outfit.missing > 0 { return "\(sjelCount(outfit.missing, "piece")) missing" }
        if let planned = outfit.planned, planned >= Calendar.current.startOfDay(for: .now) { return PlanDate.label(planned, now: .now) }
        guard let last = outfit.worn.first else { return outfit.occasion.isEmpty ? "Not worn yet" : outfit.occasion.capitalized }
        return "Worn \(outfit.worn.count)×, last \(last.formatted(.dateTime.day().month(.abbreviated)))"
    }

    private func wear(_ outfit: Outfit) {
        let values = outfit.wearing(.now)
        guard !values.isEmpty else { return book.report("Already worn today") }
        Task { await book.save(outfit.record, values: values, done: "Worn today: \(outfit.name)") }
    }
}

/// The pieces as they are worn: head and layers above, trousers below, shoes at the end, small extras beside them.
public struct OutfitFigure: View {
    let pieces: [GearItem]
    public init(pieces: [GearItem]) { self.pieces = pieces }

    public var body: some View {
        let layers = Dictionary(grouping: pieces) { OutfitLayer($0) ?? .extra }
        let upper = [OutfitLayer.outer, .middle, .top].compactMap { layers[$0]?.first }
        let side = (layers[.head] ?? []) + (layers[.extra] ?? [])
        GeometryReader { frame in
            let gap = SjelSpacing.s, height = frame.size.height - 2 * gap
            HStack(spacing: gap) {
                VStack(spacing: gap) {
                    HStack(spacing: gap) { ForEach(upper) { tile($0) } }.frame(height: height * 0.42)
                    HStack(spacing: gap) { ForEach(layers[.bottom] ?? []) { tile($0) } }.frame(height: height * 0.36)
                    HStack(spacing: gap) { ForEach(layers[.shoes] ?? []) { tile($0) } }.frame(height: height * 0.22)
                }
                if !side.isEmpty { VStack(spacing: gap) { ForEach(side.prefix(4)) { tile($0) } }.frame(width: frame.size.width * 0.24) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pieces.map(\.name).joined(separator: ", "))
    }

    private func tile(_ item: GearItem) -> some View {
        OutfitPiece(item: item)
            .clipShape(.rect(cornerRadius: SjelRadius.inset, style: .continuous))
            .transition(.blurReplace)
            .id(item.id)
    }
}

/// The photo of a piece. Without one, the symbol of its layer and its name.
private struct OutfitPiece: View {
    let item: GearItem
    var showsName = true

    var body: some View {
        Color.clear.overlay {
            if item.photoURL != nil {
                // The whole piece on the backdrop of its photo. A wide tile would cut the legs off trousers.
                GearThumbnail(item: item, maxPixelSize: 500, contentMode: .fit).background(Color(red: 0.96, green: 0.96, blue: 0.97))
            } else {
                VStack(spacing: SjelSpacing.xs) {
                    Image(systemName: OutfitLayer(item)?.symbol ?? "hanger").font(.title2)
                    if showsName { Text(item.name).font(.caption).multilineTextAlignment(.center).lineLimit(2) }
                }
                .foregroundStyle(SjelText.secondary)
                .padding(SjelSpacing.xs)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.primary.opacity(0.05))
            }
        }
        .clipped()
    }
}

/// One row of pictures for each layer. A swipe or an arrow changes the piece, as in a wardrobe.
struct OutfitComposer: View {
    @Environment(\.dismiss) private var dismiss
    let advisor: OutfitAdvisor
    let book: RecordBook
    let hour: Int
    let outfit: Outfit?
    @State private var chosen: [OutfitLayer: String]
    @State private var name: String
    @State private var occasion: String
    @State private var isPlanned: Bool
    @State private var day: Date
    @State private var isSaving = false

    init(advisor: OutfitAdvisor, book: RecordBook, hour: Int, start: OutfitsPage.Composition) {
        (self.advisor, self.book, self.hour, outfit) = (advisor, book, hour, start.outfit)
        var chosen: [OutfitLayer: String] = [:]
        for piece in start.pieces { if let layer = OutfitLayer(piece), chosen[layer] == nil { chosen[layer] = piece.id } }
        // A new set starts with the first piece of each needed layer.
        if start.pieces.isEmpty { for layer in OutfitLayer.needed { chosen[layer] = advisor.pieces(layer).first?.id } }
        _chosen = State(initialValue: chosen)
        _name = State(initialValue: start.outfit?.name ?? "")
        _occasion = State(initialValue: start.outfit?.occasion ?? "")
        _isPlanned = State(initialValue: start.outfit == nil || start.outfit?.planned != nil)
        _day = State(initialValue: start.outfit?.planned ?? Calendar.current.startOfDay(for: .now))
    }

    private var pieces: [GearItem] { OutfitLayer.allCases.compactMap { layer in advisor.pieces(layer).first { $0.id == chosen[layer] } } }
    /// Two colours or kinds say more than a number.
    private var proposedName: String { pieces.filter { OutfitLayer($0) == .top || OutfitLayer($0) == .bottom }.map(\.name).joined(separator: " and ") }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: SjelSpacing.l) {
                    ForEach([OutfitLayer.top, .middle, .outer, .bottom, .shoes, .head, .extra]) { layer in
                        if !advisor.pieces(layer).isEmpty { LayerRow(layer: layer, pieces: advisor.pieces(layer), chosen: $chosen[layer]) }
                    }
                    VStack(spacing: SjelSpacing.m) {
                        TextField("Name", text: $name, prompt: Text(proposedName)).accessibilityIdentifier("sjel.outfits.name")
                        Divider()
                        TextField("Occasion", text: $occasion, prompt: Text("Occasion, such as work"))
                        Divider()
                        Toggle("Plan for a day", isOn: $isPlanned.animation(.snappy))
                        if isPlanned { DatePicker("Day", selection: $day, displayedComponents: .date) }
                    }
                    .textFieldStyle(.plain)
                    .padding(SjelSpacing.l).sjelTileSurface().padding(.horizontal, SjelSpacing.l)
                }
                .padding(.vertical, SjelSpacing.l)
            }
            .sjelBackdrop(hour: hour)
            .navigationTitle(outfit == nil ? "New Outfit" : "Outfit")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(isSaving || !OutfitLayer.needed.allSatisfy { chosen[$0] != nil }).accessibilityIdentifier("sjel.outfits.save")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 680)
        #endif
    }

    private func save() {
        isSaving = true
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? proposedName : name
        var values: [String: RecordValue] = ["pieces": .words(pieces.map(\.id)), "planned": isPlanned ? .text(PlanDate.text(day: day)) : ""]
        let word = occasion.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        values["occasion"] = .text(word)
        Task {
            defer { isSaving = false }
            let isDone = if let outfit {
                await book.save(outfit.record, values: values, name: title == outfit.name ? nil : title, done: "Saved: \(title)")
            } else {
                await book.add(name: title, values: values.filter { $0.value != "" }, done: "Saved: \(title)")
            }
            if isDone { dismiss() }
        }
    }
}

private struct LayerRow: View {
    let layer: OutfitLayer
    let pieces: [GearItem]
    @Binding var chosen: String?
    @State private var shown: String?

    var body: some View {
        let isOn = chosen != nil
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            HStack {
                Text(layer.title).font(.headline)
                Spacer()
                if !OutfitLayer.needed.contains(layer) {
                    Toggle(layer.title, isOn: Binding { isOn } set: { chosen = $0 ? shown ?? pieces.first?.id : nil }).labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            .padding(.horizontal, SjelSpacing.l)
            if isOn {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: SjelSpacing.m) {
                        ForEach(pieces) { piece in
                            let isChosen = chosen == piece.id
                            Button { withAnimation(.snappy) { shown = piece.id } } label: {
                                VStack(spacing: SjelSpacing.xs) {
                                    OutfitPiece(item: piece, showsName: false)
                                        .frame(width: 150, height: 150)
                                        .clipShape(.rect(cornerRadius: SjelRadius.tile, style: .continuous))
                                        .overlay { RoundedRectangle(cornerRadius: SjelRadius.tile, style: .continuous).strokeBorder(Color.accentColor, lineWidth: isChosen ? 2.5 : 0) }
                                    Text(piece.name).font(.footnote).lineLimit(1).frame(width: 150).foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(SjelText.secondary))
                                }
                            }
                            .buttonStyle(.plain)
                            .scrollTransition(.interactive, axis: .horizontal) { view, phase in view.scaleEffect(phase.isIdentity ? 1 : 0.9).opacity(phase.isIdentity ? 1 : 0.65) }
                            .accessibilityAddTraits(isChosen ? .isSelected : [])
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $shown, anchor: .center)
                .contentMargins(.horizontal, SjelSpacing.l, for: .scrollContent)
                .frame(height: 176)
                .sensoryFeedback(.selection, trigger: chosen)
            }
        }
        .animation(.snappy, value: isOn)
        .onAppear { shown = chosen }
        .onChange(of: shown) { _, new in if isOn, let new { chosen = new } }
    }
}
