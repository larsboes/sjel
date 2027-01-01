import AppKit
import SjelKit
import SwiftUI

/// The tile under the pointer. It is outside the state of the map, so that moving the pointer draws only the glance card.
@MainActor @Observable
final class StoragePointer {
    var tile: String?
    var location: CGPoint = .zero
}

/// Every location as a tile. The area is its size, the colour and the symbol say what removing it means.
/// The tiles are views and not one Canvas: a map has at most `StorageTile.limit` of them, and they move when a filter changes.
struct StorageMapView: View {
    let items: [StorageLocationItem]
    /// How many levels are open. It names the level for the animation.
    let level: Int
    let isDeeper: Bool
    let selected: String?
    /// The folder that is being measured.
    let opening: String?
    /// The change of a location since the last saved scan, as text.
    let change: (String) -> String?
    let select: (String?) -> Void
    let open: (StorageTile) -> Void
    let back: () -> Void
    @State var pointer = StoragePointer()

    /// The tile that the keys stand on. Nil after a click outside.
    @State private var cursor: String?
    @State private var clicks = StorageClicks()
    @State private var anchor: UnitPoint = .center
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { space in
            let tiles = StorageTile.tiles(items, in: space.size)
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(tiles) { tile in
                        StorageTileView(tile: tile, isSelected: tile.id == marked, isOpening: tile.id == opening, isDimmed: opening != nil && tile.id != opening)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(tile.name)
                            .accessibilityValue(facts(tile).joined(separator: ", "))
                            .accessibilityAddTraits(tile.id == selected ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { tile.item == nil ? enter(tile, in: space.size) : pick(tile.id) }
                            .accessibilityActions {
                                if tile.canOpen { Button("Open Folder") { enter(tile, in: space.size) } }
                            }
                            .offset(x: tile.frame.minX, y: tile.frame.minY)
                            .transition(.opacity)
                    }
                }
                .frame(width: space.size.width, height: space.size.height, alignment: .topLeading)
                .id(level)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .scale(scale: isDeeper ? 0.6 : 1.12, anchor: isDeeper ? anchor : .center).combined(with: .opacity), removal: .opacity))
                StorageGlance(pointer: pointer, tiles: tiles, selected: marked, size: space.size, change: change)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let place):
                    let tile = Self.hit(place, in: tiles)?.id
                    if pointer.tile != tile { pointer.tile = tile }
                    pointer.location = place
                case .ended: pointer.tile = nil
                }
            }
            .gesture(SpatialTapGesture().onEnded { tap in
                isFocused = true
                let step = clicks.click(Self.hit(tap.location, in: tiles), at: tap.location, time: ProcessInfo.processInfo.systemUptime,
                                        interval: NSEvent.doubleClickInterval)
                switch step {
                case .select(let id): id == selected ? leave() : pick(id)
                case .open(let id):
                    if let tile = tiles.first(where: { $0.id == id }) { enter(tile, in: space.size) }
                case .none: break
                }
            })
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onMoveCommand { direction in
                guard let next = marked.map({ StorageTile.next(from: $0, direction, in: tiles) }) ?? tiles.first?.id else { return }
                // The smaller ones have no inspector. The keys only stand on them.
                if next == StorageTile.smallerID { cursor = next } else { pick(next) }
            }
            .onKeyPress(.return) {
                guard let tile = tiles.first(where: { $0.id == marked }), tile.canOpen else { return .ignored }
                enter(tile, in: space.size)
                return .handled
            }
            .onExitCommand(perform: back)
        }
        .onChange(of: selected) { _, id in cursor = id }
        .onChange(of: level) {
            cursor = nil
            pointer.tile = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Storage map")
    }

    private var marked: String? { cursor ?? selected }

    private func pick(_ id: String) {
        cursor = id
        select(id)
    }

    private func leave() {
        cursor = nil
        select(nil)
    }

    private func enter(_ tile: StorageTile, in size: CGSize) {
        guard tile.canOpen else { return }
        anchor = UnitPoint(x: tile.frame.midX / size.width, y: tile.frame.midY / size.height)
        // An open inspector shows the folder around the new tiles.
        if selected != nil, let item = tile.item { select(item.id) }
        open(tile)
    }

    static func hit(_ place: CGPoint, in tiles: [StorageTile]) -> StorageTile? { tiles.first { $0.frame.contains(place) } }

    private func facts(_ tile: StorageTile) -> [String] {
        [StorageReport.format(tile.bytes), tile.removal?.meaning, tile.item?.location.owner, change(tile.id)].compactMap { $0 }
    }
}

struct StorageTileView: View {
    let tile: StorageTile
    let isSelected: Bool
    let isOpening: Bool
    let isDimmed: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private static let gap: CGFloat = 3

    private var size: CGSize {
        CGSize(width: max(tile.frame.width - Self.gap, 1), height: max(tile.frame.height - Self.gap, 1))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: min(SjelRadius.card, min(size.width, size.height) / 5), style: .continuous)
        let isLarge = size.width > 170 && size.height > 100
        let fill = tile.removal.map { AnyShapeStyle(Color($0.fill(scheme))) } ?? AnyShapeStyle(SjelSurface.card)
        shape.fill(fill)
            // A little shade at the foot, so that the text above keeps its contrast, and a fine bright edge like the cards.
            .overlay { shape.fill(LinearGradient(colors: [.clear, .black.opacity(scheme == .dark ? 0.12 : 0.04)], startPoint: .center, endPoint: .bottom)) }
            .overlay { edge(shape) }
            .overlay(alignment: .topLeading) {
                label(isLarge: isLarge)
                    .foregroundStyle(tile.removal.map { AnyShapeStyle(Color($0.ink(scheme))) } ?? AnyShapeStyle(.primary))
                    .padding(isLarge ? SjelSpacing.m : SjelSpacing.s)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
            }
            .overlay { if isOpening { ProgressView().controlSize(.small).padding(SjelSpacing.s).glassEffect(.regular, in: .circle) } }
            .clipShape(shape)
            .overlay { if isSelected { shape.strokeBorder(.primary, lineWidth: 2.5) } }
            .opacity(isDimmed ? 0.45 : 1)
            .frame(width: size.width, height: size.height)
            .padding(Self.gap / 2)
    }

    @ViewBuilder
    private func edge(_ shape: RoundedRectangle) -> some View {
        if contrast == .increased {
            shape.strokeBorder(.primary.opacity(0.7), lineWidth: 1.5)
        } else if tile.removal == nil {
            // Many things in one tile, so it looks like none of the colours.
            shape.strokeBorder(SjelText.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        } else {
            shape.strokeBorder(.white.opacity(scheme == .dark ? 0.12 : 0.45), lineWidth: 1)
        }
    }

    private var symbol: some View { Image(systemName: tile.removal?.symbol ?? "square.grid.2x2").imageScale(.small) }

    /// The most that fits without cutting a word. The name counts more than the size, and the symbol moves above it in a narrow tile.
    @ViewBuilder
    private func label(isLarge: Bool) -> some View {
        // Fast path for tiny tiles so ViewThatFits skips measuring all label candidates on every resize frame.
        if size.width <= 60 || size.height <= 44 {
            symbol.font(.callout.weight(.semibold))
        } else {
            let short = Self.twoLines(tile.name), canWrap = short != tile.name
            let bytes = StorageReport.format(tile.bytes)
            ViewThatFits {
                Group {
                    labelText(tile.name, bytes: bytes, isLarge: isLarge)
                    if canWrap { labelText(short, bytes: bytes, isLarge: isLarge) }
                    if canWrap { labelText(short, bytes: bytes, isLarge: isLarge, isStacked: true) }
                }
                Group {
                    labelText(tile.name, bytes: bytes, isLarge: isLarge, font: .footnote)
                    if canWrap { labelText(short, bytes: bytes, isLarge: isLarge, font: .footnote) }
                    if canWrap { labelText(short, bytes: bytes, isLarge: isLarge, isStacked: true, font: .footnote) }
                }
                Group {
                    labelText(tile.name, bytes: bytes, isLarge: isLarge, showsSize: false, font: .footnote)
                    if canWrap { labelText(short, bytes: bytes, isLarge: isLarge, showsSize: false, font: .footnote) }
                }
                VStack(alignment: .leading, spacing: 2) {
                    symbol
                    Text(tile.name).lineLimit(size.height > 74 ? 2 : 1).truncationMode(.middle)
                }
                .font(.footnote.weight(.semibold))
            }
        }
    }

    private func labelText(
        _ name: String?,
        bytes: String,
        isLarge: Bool,
        showsSize: Bool = true,
        isStacked: Bool = false,
        font: Font = .callout
    ) -> some View {
        let line = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: SjelSpacing.xs))
        return VStack(alignment: .leading, spacing: 2) {
            line {
                symbol
                if let name { Text(name) }
            }
            .font(isLarge ? .headline : font.weight(.semibold))
            if showsSize { Text(bytes).font(isLarge ? .title2.weight(.medium) : font).monospacedDigit() }
        }
        .fixedSize()
    }

    /// Breaks a name at the space or slash nearest to its middle.
    static func twoLines(_ name: String) -> String {
        let middle = name.count / 2
        let breaks = name.enumerated().filter { $0.element == " " || $0.element == "/" }.map(\.offset)
        guard let cut = breaks.min(by: { abs($0 - middle) < abs($1 - middle) }) else { return name }
        let index = name.index(name.startIndex, offsetBy: cut)
        let isSpace = name[index] == " "
        return String(name[...index]).trimmingCharacters(in: .whitespaces) + "\n" + name[name.index(after: index)...].drop { isSpace && $0 == " " }
    }
}

/// The outline and the card for the tile under the pointer.
private struct StorageGlance: View {
    let pointer: StoragePointer
    let tiles: [StorageTile]
    let selected: String?
    let size: CGSize
    let change: (String) -> String?
    @State private var card: CGSize = .zero

    var body: some View {
        if let tile = tiles.first(where: { $0.id == pointer.tile }) {
            RoundedRectangle(cornerRadius: min(SjelRadius.card, min(tile.frame.width, tile.frame.height) / 5), style: .continuous)
                .strokeBorder(.primary.opacity(0.55), lineWidth: 1.5)
                .frame(width: max(tile.frame.width - 3, 1), height: max(tile.frame.height - 3, 1))
                .offset(x: tile.frame.minX + 1.5, y: tile.frame.minY + 1.5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            // The inspector already shows the selected one.
            if tile.id != selected { glance(tile) }
        }
    }

    private func glance(_ tile: StorageTile) -> some View {
        let place = pointer.location
        let comesBack = tile.smaller.filter { StorageRemoval($0.location.kind) == .comesBack }.compactMap(\.bytes).reduce(0, +)
        return VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            Text(tile.name).font(.headline).lineLimit(2)
            Text([StorageReport.format(tile.bytes), tile.item?.location.owner].compactMap { $0 }.joined(separator: " · "))
                .monospacedDigit()
            if let removal = tile.removal { meaning(removal.meaning, removal) }
            if comesBack > 0 { meaning("\(StorageReport.format(comesBack)) comes back by itself", .comesBack) }
            if let text = change(tile.id) { Text(text).monospacedDigit() }
            if tile.canOpen {
                Text(tile.item == nil ? "Click to open" : "Double-click to open").font(.footnote).foregroundStyle(SjelText.secondary).padding(.top, 2)
            }
        }
        .font(.callout)
        .foregroundStyle(.primary)
        .padding(SjelSpacing.m)
        .frame(maxWidth: 280, alignment: .leading)
        .fixedSize()
        // Glass takes light or dark from the tiles behind it, and they are both. The material keeps the text readable.
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous).strokeBorder(.primary.opacity(0.14)) }
        .shadow(color: .black.opacity(0.22), radius: 14, y: 5)
        .onGeometryChange(for: CGSize.self, of: \.size) { card = $0 }
        // Beside the pointer, on the side with room.
        .offset(x: place.x + 16 + card.width > size.width ? max(place.x - 12 - card.width, 0) : place.x + 16,
                y: min(place.y + 16, max(size.height - card.height - SjelSpacing.s, 0)))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func meaning(_ text: String, _ removal: StorageRemoval) -> some View {
        HStack(spacing: 6) {
            StorageSwatch(removal: removal)
            Text(text)
        }
    }
}

/// The colour and the symbol of a group.
private struct StorageSwatch: View {
    let removal: StorageRemoval
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image(systemName: removal.symbol)
            .font(.caption2.weight(.bold))
            .foregroundStyle(Color(removal.ink(scheme)))
            .frame(width: 18, height: 18)
            .background(Color(removal.fill(scheme)), in: RoundedRectangle(cornerRadius: SjelRadius.chip, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A name of the legend with its colour, symbol and size. It filters the map. Nil stands for everything.
struct StorageLegendButton: View {
    let removal: StorageRemoval?
    let bytes: Int64
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let removal { StorageSwatch(removal: removal) }
                Text(removal?.rawValue ?? "All").fontWeight(isSelected ? .semibold : .regular)
                Text(StorageReport.format(bytes)).monospacedDigit().foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(SjelText.secondary))
            }
            .font(.callout)
            .fixedSize()
            .padding(.leading, removal == nil ? SjelSpacing.m : SjelSpacing.s)
            .padding(.trailing, SjelSpacing.m)
            .frame(minHeight: 28)
            .contentShape(.capsule)
            .glassEffect(isSelected ? .regular.tint(.accentColor.opacity(0.34)).interactive() : .regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .help(removal.map { "\($0.meaning). Clones and snapshots can keep space in use." } ?? "Every listed location. Not an estimate of space you can free.")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
