import SjelKit
import SwiftUI

/// What happens when a location is removed. The map colours by this, because it answers what is safe to reclaim.
enum StorageRemoval: String, CaseIterable, Identifiable, Sendable {
    case comesBack = "Comes Back"
    case checkFirst = "Check First"
    case reinstall = "Install Again"
    case couldBeLost = "Could Be Lost"
    case managed = "macOS"
    var id: String { rawValue }

    init(_ kind: StorageKind) {
        self = switch kind {
        case .rebuildable: .comesBack
        // Git ignores results that nothing rebuilds too, and an emptied Trash does not come back.
        case .ignored, .leftover, .trash: .checkFirst
        case .application: .reinstall
        case .appData, .personal, .retained: .couldBeLost
        case .system: .managed
        }
    }

    var symbol: String {
        switch self {
        case .comesBack: "arrow.clockwise"
        case .checkFirst: "magnifyingglass"
        case .reinstall: "arrow.down.app"
        case .couldBeLost: "lock"
        case .managed: "gearshape"
        }
    }

    var meaning: String {
        switch self {
        case .comesBack: "Comes back by itself"
        case .checkFirst: "Check what it holds first"
        case .reinstall: "You can install it again"
        case .couldBeLost: "May be the only copy"
        case .managed: "macOS manages it"
        }
    }

    /// Space that comes back stands out. What could be lost is often the largest part, so it is grey, like what macOS manages.
    /// `StorageMapTests` checks the text. The symbol tells the colours apart as well.
    func fill(_ scheme: ColorScheme) -> Color.Resolved {
        let dark = scheme == .dark
        return switch self {
        case .comesBack: .storage(dark ? 0x3BAEB3 : 0x0B6E75)
        case .checkFirst: .storage(dark ? 0x8F6C1C : 0xF2C062)
        case .reinstall: .storage(dark ? 0x2F68A8 : 0x9CC6FA)
        case .couldBeLost: .storage(dark ? 0x333338 : 0xE8E8EC)
        case .managed: .storage(dark ? 0x65666D : 0xA8A9B0)
        }
    }

    /// The text on `fill`.
    func ink(_ scheme: ColorScheme) -> Color.Resolved {
        switch (self == .comesBack, scheme == .dark) {
        case (true, false), (false, true): .storage(0xFFFFFF)
        case (true, true): .storage(0x10282A)
        case (false, false): .storage(0x1D1D1F)
        }
    }
}

private extension Color.Resolved {
    static func storage(_ hex: UInt32) -> Self {
        .init(red: Float(hex >> 16 & 0xFF) / 255, green: Float(hex >> 8 & 0xFF) / 255, blue: Float(hex & 0xFF) / 255)
    }
}

/// Fills a rectangle with one rectangle per weight, each as close to a square as it gets.
/// The method is from "Squarified Treemaps" (Bruls, Huizing, van Wijk, 2000).
enum Treemap {
    /// One frame per weight, in the same order. The areas have the ratios of the weights.
    /// A weight that is not above zero gets an empty frame. Give the largest weight first for the best shapes.
    static func layout(_ weights: [Double], in bounds: CGRect) -> [CGRect] {
        var frames = Array(repeating: CGRect.zero, count: weights.count)
        let used = weights.indices.filter { weights[$0] > 0 && weights[$0].isFinite }
        let total = used.reduce(0) { $0 + weights[$1] }
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return frames }
        let scale = Double(bounds.width * bounds.height) / total
        var free = bounds, row: [Int] = [], rowArea = 0.0

        /// The longest shape in a row, as length by width.
        func worst(_ indices: [Int], _ area: Double) -> Double {
            let side = Double(min(free.width, free.height))
            guard side > 0, area > 0 else { return .infinity }
            let depth = area / side
            return indices.map { index in
                let length = weights[index] * scale / depth
                return max(length / depth, depth / length)
            }.max() ?? .infinity
        }

        func placeRow() {
            let isColumn = free.width >= free.height
            let depth = CGFloat(rowArea) / max(isColumn ? free.height : free.width, .leastNonzeroMagnitude)
            var start = isColumn ? free.minY : free.minX
            for index in row {
                let length = CGFloat(weights[index] * scale) / max(depth, .leastNonzeroMagnitude)
                frames[index] = isColumn ? CGRect(x: free.minX, y: start, width: depth, height: length)
                    : CGRect(x: start, y: free.minY, width: length, height: depth)
                start += length
            }
            if isColumn {
                free = CGRect(x: free.minX + depth, y: free.minY, width: max(free.width - depth, 0), height: free.height)
            } else {
                free = CGRect(x: free.minX, y: free.minY + depth, width: free.width, height: max(free.height - depth, 0))
            }
            (row, rowArea) = ([], 0)
        }

        for index in used {
            let area = weights[index] * scale
            if !row.isEmpty, worst(row + [index], rowArea + area) > worst(row, rowArea) { placeRow() }
            row.append(index)
            rowArea += area
        }
        placeRow()
        return frames
    }
}

/// One rectangle of the storage map: a location, or the ones that are too small to show.
struct StorageTile: Identifiable, Sendable {
    enum Content: Sendable {
        case item(StorageLocationItem)
        case smaller([StorageLocationItem])
    }

    static let smallerID = "smaller"
    /// About the room for a symbol and a short name.
    static let minimumArea: CGFloat = 2_400
    /// More tiles than this are a cloud of small names.
    static let limit = 36

    let content: Content
    let bytes: Int64
    var frame: CGRect = .zero

    var id: String { item?.id ?? Self.smallerID }
    var item: StorageLocationItem? {
        if case .item(let item) = content { item } else { nil }
    }
    var smaller: [StorageLocationItem] {
        if case .smaller(let items) = content { items } else { [] }
    }
    /// Nil for the smaller ones, which can mean different things.
    var removal: StorageRemoval? { item.map { StorageRemoval($0.location.kind) } }
    var name: String { item?.location.name ?? "\(smaller.count) smaller" }
    var canOpen: Bool { item?.isFolder ?? true }

    /// The tiles of a map, largest first. Items without a size are left out.
    static func tiles(_ items: [StorageLocationItem], in size: CGSize) -> [StorageTile] {
        let sized = items.filter { ($0.bytes ?? 0) > 0 }.sorted {
            let first = $0.bytes ?? 0, second = $1.bytes ?? 0
            return first == second ? $0.id < $1.id : first > second
        }
        let total = sized.reduce(0) { $0 + ($1.bytes ?? 0) }
        guard total > 0, size.width > 0, size.height > 0 else { return [] }
        let least = Double(minimumArea / (size.width * size.height)) * Double(total)
        var kept = sized.prefix(limit).prefix { Double($0.bytes ?? 0) >= least }
        if kept.isEmpty { kept = sized.prefix(1) }
        var rest = Array(sized.dropFirst(kept.count))
        // The tile of the rest needs room for its label too.
        if !rest.isEmpty, kept.count > 1, rest.count == 1 || Double(sum(rest)) < least {
            rest.insert(kept.removeLast(), at: 0)
        }
        var tiles = kept.map { StorageTile(content: .item($0), bytes: $0.bytes ?? 0) }
        if !rest.isEmpty {
            let tile = StorageTile(content: .smaller(rest), bytes: sum(rest))
            tiles.insert(tile, at: tiles.firstIndex { $0.bytes < tile.bytes } ?? tiles.endIndex)
        }
        let frames = Treemap.layout(tiles.map { Double($0.bytes) }, in: CGRect(origin: .zero, size: size))
        for index in tiles.indices { tiles[index].frame = frames[index] }
        return tiles
    }

    private static func sum(_ items: [StorageLocationItem]) -> Int64 { items.compactMap(\.bytes).reduce(0, +) }

    /// The tile beside `id` in a direction: the nearest one that touches the same line.
    static func next(from id: String, _ direction: MoveCommandDirection, in tiles: [StorageTile]) -> String? {
        guard let from = tiles.first(where: { $0.id == id })?.frame else { return tiles.first?.id }
        var best: (id: String, cost: CGFloat)?
        for tile in tiles where tile.id != id {
            let to = tile.frame
            let isSideways = direction == .left || direction == .right
            let distance: CGFloat = switch direction {
            case .left: from.minX - to.maxX
            case .right: to.minX - from.maxX
            case .up: from.minY - to.maxY
            case .down: to.minY - from.maxY
            @unknown default: -.infinity
            }
            let (low, high, middle) = isSideways ? (to.minY, to.maxY, from.midY) : (to.minX, to.maxX, from.midX)
            let overlap = isSideways ? min(from.maxY, to.maxY) - max(from.minY, to.minY) : min(from.maxX, to.maxX) - max(from.minX, to.minX)
            guard distance > -0.5, overlap > 0.5 else { continue }
            let aside = max(low - middle, middle - high, 0)
            let cost = max(distance, 0) * 1_000 + aside
            if cost < best?.cost ?? .infinity { best = (tile.id, cost) }
        }
        return best?.id
    }
}

/// Where the map is: the open folders, the filter and the folder that Sjel measures now.
struct StorageMapState {
    private(set) var levels: [StorageLevel] = []
    /// The folder that is being measured.
    private(set) var opening: StorageLocationItem?
    /// The last step went into a folder. The animation follows it.
    private(set) var isDeeper = true
    /// Applies to the overview. A folder has one kind of content.
    var filter: StorageRemoval?
    /// Folders that were measured since the scan.
    private var measured: [String: StorageLevel] = [:]

    mutating func open(_ folder: StorageLocationItem) {
        guard folder.isFolder else { return }
        if let level = measured[folder.id] { push(level) } else { opening = folder }
    }

    mutating func open(smaller items: [StorageLocationItem]) {
        push(StorageLevel(folder: nil, title: "\(items.count) smaller", items: items))
    }

    /// Ignores a folder that is no longer wanted.
    mutating func finish(_ level: StorageLevel) {
        guard let opening, level.folder?.id == opening.id else { return }
        measured[opening.id] = level
        push(level)
    }

    private mutating func push(_ level: StorageLevel) {
        opening = nil
        isDeeper = true
        levels.append(level)
    }

    /// Stops the measurement, or goes up one level. Returns the folder that it left.
    @discardableResult
    mutating func back() -> String? {
        if opening != nil {
            opening = nil
            return nil
        }
        isDeeper = false
        return levels.popLast()?.folder?.id
    }

    /// Keeps the first `depth` levels. 0 is the overview.
    mutating func go(to depth: Int) {
        opening = nil
        isDeeper = false
        levels = Array(levels.prefix(depth))
    }

    /// The items of the open level.
    func items(_ overview: [StorageLocationItem]) -> [StorageLocationItem] {
        levels.last?.items ?? overview.filter { filter == nil || StorageRemoval($0.location.kind) == filter }
    }

    /// An open folder stays in the inspector although it has no tile.
    func isOpen(_ id: String) -> Bool { opening?.id == id || levels.contains { $0.folder?.id == id } }
}

/// Tells a click from a double click. The first click opens the inspector, which moves the tiles,
/// so the second click counts for the tile of the first one.
struct StorageClicks {
    enum Step: Equatable { case select(String), open(String), none }

    private var last: (id: String, place: CGPoint, time: TimeInterval, isDone: Bool)?

    mutating func click(_ tile: StorageTile?, at place: CGPoint, time: TimeInterval, interval: TimeInterval) -> Step {
        if let last, time - last.time <= interval, hypot(place.x - last.place.x, place.y - last.place.y) < 6 {
            self.last = nil
            return last.isDone ? .none : .open(last.id)
        }
        guard let tile else {
            last = nil
            return .none
        }
        // The smaller ones have no inspector, so one click opens them.
        let opens = tile.item == nil
        last = (tile.id, place, time, opens || !tile.canOpen)
        return opens ? .open(tile.id) : .select(tile.id)
    }
}
