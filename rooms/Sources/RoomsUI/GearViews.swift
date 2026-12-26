import ImageIO
import RoomsKit
import SjelKit
import SwiftUI

public extension EnvironmentValues {
    /// The vault folder, when reading a photo needs security-scoped access to it. The iPhone sets it.
    @Entry var gearVaultAccess: URL?
}

/// Bounded in-memory cache for downsampled gear thumbnails, keyed by URL, target size, and file mtime.
private final class GearThumbnailCache: @unchecked Sendable {
    static let shared = GearThumbnailCache()
    private let cache: NSCache<NSString, CGImage>

    private init() {
        let cache = NSCache<NSString, CGImage>()
        cache.countLimit = 150
        cache.totalCostLimit = 64 * 1024 * 1024
        self.cache = cache
    }

    func image(for key: String) -> CGImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: CGImage, for key: String) {
        let cost = max(1, image.bytesPerRow * image.height)
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }
}

/// The photo of an item as a small preview, read in the background and cached.
public struct GearThumbnail: View {
    let item: GearItem
    let maxPixelSize: Int
    let contentMode: ContentMode
    @Environment(\.gearVaultAccess) private var vault
    @State private var image: CGImage?

    public init(item: GearItem, maxPixelSize: Int = 600, contentMode: ContentMode = .fill) {
        self.item = item
        self.maxPixelSize = maxPixelSize
        self.contentMode = contentMode
    }

    private struct LoadKey: Equatable {
        let url: URL?
        let maxPixelSize: Int
    }

    public var body: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                Image(systemName: Self.symbol(for: item.category)).font(.title2).foregroundStyle(SjelText.secondary)
            }
        }
        .accessibilityHidden(true)
        .task(id: LoadKey(url: item.photoURL, maxPixelSize: maxPixelSize)) {
            guard let url = item.photoURL else { return image = nil }
            let vault = vault
            let maxPixels = maxPixelSize
            let loaded = await Task.detached(priority: .utility) {
                let accessed = vault?.startAccessingSecurityScopedResource() ?? false
                defer { if accessed { vault?.stopAccessingSecurityScopedResource() } }
                return Self.preview(url, maxPixelSize: maxPixels)
            }.value
            if !Task.isCancelled { image = loaded }
        }
    }

    private nonisolated static func preview(_ url: URL, maxPixelSize: Int) -> CGImage? {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        let cacheKey = "\(url.path)|\(maxPixelSize)|\(mtime)"
        if let cached = GearThumbnailCache.shared.image(for: cacheKey) {
            return cached
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Item photos can have 12 megapixels. A card needs far fewer.
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary) else { return nil }
        GearThumbnailCache.shared.store(thumb, for: cacheKey)
        return thumb
    }

    private static func symbol(for category: String) -> String {
        switch category {
        case "clothing": "tshirt"
        case "footwear": "shoe"
        case "bags": "backpack"
        case "tech": "laptopcomputer"
        case "sports": "figure.run"
        case "household": "lamp.table"
        case "tools": "wrench.and.screwdriver"
        default: "cube"
        }
    }
}

/// One item in the grid. The caller adds the tap or the menu.
public struct GearCard: View {
    let item: GearItem
    let isSelected: Bool

    public init(_ item: GearItem, isSelected: Bool = false) {
        self.item = item
        self.isSelected = isSelected
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            Color.clear
                .frame(height: 112)
                .overlay { GearThumbnail(item: item) }
                .clipShape(.rect(cornerRadius: SjelRadius.inset))
                .overlay(alignment: .topTrailing) {
                    if item.modelURL != nil {
                        Text("3D").font(.footnote.weight(.bold))
                            .padding(.horizontal, SjelSpacing.s).padding(.vertical, 2)
                            .background(SjelSurface.card, in: .capsule)
                            .padding(6)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill").font(.title3)
                            .symbolRenderingMode(.palette).foregroundStyle(SjelText.onAccent, Color.accentColor)
                            .padding(6)
                    }
                }
            Text(item.name).font(.callout.weight(.semibold)).lineLimit(1)
            Text(item.detail).font(.footnote).foregroundStyle(SjelText.secondary).lineLimit(1)
        }
        .foregroundStyle(.primary)
        .padding(SjelSpacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sjelCardSurface()
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: SjelRadius.card))
                    .allowsHitTesting(false)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([item.name, item.detail] + (item.modelURL == nil ? [] : ["3D model"])).joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The grid with its room, shelf or category titles.
public struct GearGrid<Card: View>: View {
    let sections: [GearSection]
    let columns: [GridItem]
    let card: (GearItem) -> Card

    public init(_ sections: [GearSection], columns: [GridItem], @ViewBuilder card: @escaping (GearItem) -> Card) {
        self.sections = sections
        self.columns = columns
        self.card = card
    }

    public var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: SjelSpacing.m) {
            ForEach(sections) { section in
                ForEach(section.groups) { group in
                    Section {
                        ForEach(group.items) { card($0) }
                    } header: {
                        header(section, group)
                    }
                }
            }
        }
    }

    @ViewBuilder private func header(_ section: GearSection, _ group: GearSection.Group) -> some View {
        let isFirst = group.id == section.groups.first?.id && !section.title.isEmpty
        if isFirst || !group.title.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                if isFirst {
                    HStack(spacing: SjelSpacing.s) {
                        Text(section.title).font(.title3.weight(.semibold))
                        Text("\(section.count)").font(.title3).foregroundStyle(SjelText.secondary)
                    }
                    .padding(.top, SjelSpacing.s)
                }
                if !group.title.isEmpty {
                    Text(group.title).font(.subheadline.weight(.medium)).foregroundStyle(SjelText.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }
}

/// All, No Room and the categories, with counts.
public struct GearChips: View {
    let choices: [GearFilter.Choice]
    @Binding var kind: GearFilter.Kind

    public init(_ choices: [GearFilter.Choice], kind: Binding<GearFilter.Kind>) {
        self.choices = choices
        _kind = kind
    }

    public var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: SjelSpacing.s) {
                ForEach(choices) { choice in
                    SjelChip(choice.title, count: "\(choice.count)", isSelected: kind == choice.kind) { kind = choice.kind }
                }
            }
        }
        // `hidden` still shows the bar when the Mac always shows scroll bars.
        .scrollIndicators(.never)
        #if os(iOS)
        // The chips reach the edge of the screen. On the Mac they would cover the details.
        .scrollClipDisabled()
        #endif
    }
}

/// Room and shelf for the selected items. A choice changes nothing until **Move**. The Mac puts it into its own bar.
public struct GearMoveBar: View {
    private enum Field: String { case room = "Room", shelf = "Shelf" }

    let count: Int
    let places: GearPlaces
    let move: (_ room: String?, _ shelf: String?) -> Void
    @State private var room: String?
    @State private var shelf: String?
    @State private var naming: Field?
    @State private var newName = ""

    public init(count: Int, places: GearPlaces, move: @escaping (_ room: String?, _ shelf: String?) -> Void) {
        self.count = count
        self.places = places
        self.move = move
    }

    public var body: some View {
        HStack(spacing: SjelSpacing.s) {
            menu(.room, names: places.rooms, value: $room)
            menu(.shelf, names: places.shelves, value: $shelf)
            moveButton
                .disabled(count == 0 || (room == nil && shelf == nil))
                .accessibilityLabel(count == 1 ? "Move 1 item" : "Move \(count) items")
                .accessibilityIdentifier("sjel.gear.move")
        }
        .lineLimit(1)
        #if os(iOS)
        .padding(SjelSpacing.s)
        .glassEffect(.regular, in: .capsule)
        #endif
        .alert("New \(naming?.rawValue ?? "")", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }),
               presenting: naming) { field in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Use") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return }
                if field == .shelf { shelf = name } else { room = name }
            }
        }
    }

    private var moveButton: some View {
        let button = Button("Move \(count)") { move(room, shelf) }
        #if os(iOS)
        return button.buttonStyle(.sjelProminent)
        #else
        return button.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        #endif
    }

    private func menu(_ field: Field, names: [String], value: Binding<String?>) -> some View {
        let chosen = value.wrappedValue
        return Menu {
            Picker(field.rawValue, selection: value) {
                Text("Leave As Is").tag(String?.none)
                Text("No \(field.rawValue)").tag(String?.some(""))
                ForEach(names, id: \.self) { Text($0).tag(String?.some($0)) }
                if let chosen, !chosen.isEmpty, !names.contains(chosen) { Text(chosen).tag(String?.some(chosen)) }
            }
            .pickerStyle(.inline)
            Button("New \(field.rawValue)…") {
                newName = ""
                naming = field
            }
        } label: {
            Text(chosen.map { $0.isEmpty ? "No \(field.rawValue)" : $0 } ?? field.rawValue)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("\(field.rawValue): \(chosen.map { $0.isEmpty ? "none" : $0 } ?? "leave as is")")
        .accessibilityIdentifier("sjel.gear.move.\(field.rawValue.lowercased())")
    }
}
