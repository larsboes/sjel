import Foundation
import SjelKit

/// One item: its shared record, and its files in `Atlas/Items/Assets/<name>/` of the vault.
public struct GearItem: Identifiable, Sendable, Equatable {
    /// The record as the web app has it. A change starts from it.
    public let record: SharedRecord
    /// The newest photo and 3D scan.
    public let photoURL: URL?
    public let modelURL: URL?
    public let category: String
    public let status: String
    public let brand: String
    public let size: String
    public let color: String
    public let barcode: String
    public let widthCM: Int?
    public let depthCM: Int?
    public let heightCM: Int?
    /// `<flat>/<scan stamp>/<object id>`, set when the item is linked to a scan object.
    public let scanObject: String?
    /// The room, without link brackets. A linked scan object gives the flat.
    public let location: String
    /// The name of the shelf or box that holds the item.
    public let container: String
    /// Packing and wish fields.
    public let details: GearDetails

    public var id: String { record.id }
    public var name: String { record.name }

    public init(_ record: SharedRecord, photoURL: URL? = nil, modelURL: URL? = nil) {
        func text(_ field: String) -> String { record.fields[field]?.text ?? "" }
        func link(_ field: String) -> String { RecordValue.linkTarget(text(field)) }
        func word(_ field: String, unset: String) -> String { text(field).isEmpty ? unset : text(field).lowercased() }
        self.record = record
        self.photoURL = photoURL
        self.modelURL = modelURL
        category = word("category", unset: "other")
        status = word("status", unset: "owned")
        brand = text("brand")
        size = text("size")
        color = text("color")
        barcode = text("barcode")
        widthCM = Int(text("width_cm"))
        depthCM = Int(text("depth_cm"))
        heightCM = Int(text("height_cm"))
        scanObject = text("scan_object").isEmpty ? nil : text("scan_object")
        location = link("location")
        container = link("container")
        details = GearDetails(record.fields)
    }

    public var dimensionsLabel: String? {
        guard let w = widthCM, let d = depthCM, w > 0, d > 0 else { return nil }
        if let h = heightCM, h > 0 { return "\(w)×\(d)×\(h) cm" }
        return "\(w)×\(d) cm"
    }

    /// The second line of a card: the decision about a wish, else brand and size, else the measurements, else the category.
    public var detail: String {
        if status == "wishlist", !details.decision.isEmpty { return details.decision }
        let parts = [brand, size].filter { !$0.isEmpty }
        return parts.isEmpty ? dimensionsLabel ?? category.capitalized : parts.joined(separator: " · ")
    }

    /// The items with their files. Without the vault they have no pictures.
    public static func all(_ records: [SharedRecord], vault: URL?) -> [GearItem] {
        let folder = vault?.appending(path: "Atlas/Items/Assets")
        return records.map { record in
            let assets = folder.flatMap {
                try? FileManager.default.contentsOfDirectory(at: $0.appending(path: record.name), includingPropertiesForKeys: nil)
            } ?? []
            // File names hold the day, and a number for a second file of that day. So the last name is the newest file.
            func newest(_ types: Set<String>) -> URL? {
                assets.filter { types.contains($0.pathExtension.lowercased()) }.max {
                    $0.deletingPathExtension().lastPathComponent.compare($1.deletingPathExtension().lastPathComponent, options: .numeric) == .orderedAscending
                }
            }
            return GearItem(record, photoURL: newest(["jpg", "jpeg", "png", "heic"]), modelURL: newest(["usdz"]))
        }
    }

    /// The values that put the item in a room and on a shelf. Nil leaves the place, an empty text removes it.
    /// A place that stays the same is not in the result, because a linked scan writes `location` as a link to the flat.
    public func placing(room: String?, shelf: String?) throws -> [String: RecordValue] {
        var values: [String: RecordValue] = [:]
        if let room = room?.trimmingCharacters(in: .whitespacesAndNewlines), room != location { values["location"] = .text(room) }
        if let shelf = shelf?.filter({ !"[]|#^".contains($0) }).trimmingCharacters(in: .whitespacesAndNewlines) {
            guard shelf.isEmpty || shelf.localizedCaseInsensitiveCompare(name) != .orderedSame else { throw GearPlaceError.insideItself(name) }
            if shelf != container { values["container"] = .text(shelf) }
        }
        return values
    }
}

public enum GearPlaceError: LocalizedError, Equatable {
    case insideItself(String)
    public var errorDescription: String? {
        switch self {
        case .insideItself(let name): "‘\(name)’ cannot be its own shelf."
        }
    }
}

/// Where each item is. An item without a room is in the room of its shelf, and a box can be on a shelf.
public struct GearPlaces: Sendable {
    private let byName: [String: GearItem]
    private let holders: Set<String>
    /// Room and shelf names in use, sorted, for the menus.
    public let rooms: [String]
    public let shelves: [String]

    public init(_ all: [GearItem]) {
        let names = Dictionary(all.map { ($0.name.lowercased(), $0) }) { first, _ in first }
        func unique(_ values: [String]) -> [String] {
            Dictionary(values.filter { !$0.isEmpty }.map { ($0.lowercased(), $0) }) { first, _ in first }
                .values.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
        byName = names
        holders = Set(all.map { $0.container.lowercased() }.filter { !$0.isEmpty })
        rooms = unique(all.map(\.location))
        shelves = unique(all.map { names[$0.container.lowercased()]?.name ?? $0.container })
    }

    public func room(of item: GearItem) -> String {
        var current = item
        var seen = Set<String>()
        while current.location.isEmpty, seen.insert(current.name.lowercased()).inserted,
              let holder = byName[current.container.lowercased()] { current = holder }
        return current.location
    }

    /// The shelf whose group shows the item. A shelf that holds something is in its own group.
    public func shelf(of item: GearItem) -> String? {
        // The note of the shelf gives the spelling.
        if !item.container.isEmpty { return byName[item.container.lowercased()]?.name ?? item.container }
        return holders.contains(item.name.lowercased()) ? item.name : nil
    }
}

/// The filters above the grid.
public struct GearFilter: Equatable, Sendable {
    public enum Kind: Hashable, Sendable { case all, noRoom, retired, blackFriday, category(String), wishes(String) }
    public struct Choice: Identifiable, Equatable, Sendable {
        public let kind: Kind
        public let count: Int
        public var id: Kind { kind }
        public var title: String {
            switch kind {
            case .all: "All"
            case .noRoom: "No Room"
            case .retired: "Retired"
            case .blackFriday: "Black Friday"
            case .wishes(let note): note
            case .category(let name): name.capitalized
            }
        }
    }

    public var search = ""
    /// `all`, `owned`, `wishlist` or `packing`. Packing shows what the owner has and can pack.
    public var status = "all"
    public var isPacking: Bool { status == "packing" }
    public var kind = Kind.all

    public init() {}

    /// Every word must occur, in any order and in any field, as in `web/src/lib/ui/filter.ts`. `web/test/phone/gear-cases.json` tests both.
    private func matchesText(_ item: GearItem, _ places: GearPlaces) -> Bool {
        if isPacking { guard PackingList.isPackable(item) else { return false } } else if status != "all", item.status != status { return false }
        let words = search.split(whereSeparator: \.isWhitespace)
        if words.isEmpty { return true }
        let fields = [item.name, item.brand, item.category, item.color, item.size, places.room(of: item), places.shelf(of: item) ?? ""]
        return words.allSatisfy { word in fields.contains { $0.localizedCaseInsensitiveContains(word) } }
    }

    public func apply(to all: [GearItem], places: GearPlaces) -> [GearItem] {
        all.filter { item in
            guard matchesText(item, places) else { return false }
            if isPacking { return true }
            return switch kind {
            case .all: true
            case .noRoom: places.room(of: item).isEmpty
            case .category(let name): item.category == name
            case .retired: item.status == "retired"
            case .blackFriday: item.details.isBlackFriday
            case .wishes(let note): item.details.wishGroups.contains(note)
            }
        }
    }

    /// The chips with their counts under the current search and status. The chosen one stays, also at zero.
    public func choices(for all: [GearItem], places: GearPlaces) -> [Choice] {
        let items = all.filter { matchesText($0, places) }
        let categories = Dictionary(grouping: items, by: \.category).map { Choice(kind: .category($0), count: $1.count) }
            .sorted { ($1.count, $0.title) < ($0.count, $1.title) }
        var result = [Choice(kind: .all, count: items.count)]
        let homeless = items.count { places.room(of: $0).isEmpty }
        if homeless > 0 { result.append(Choice(kind: .noRoom, count: homeless)) }
        if status == "wishlist" {
            // The notes that collect wishes, such as a plan for one room.
            result += Dictionary(grouping: items.flatMap(\.details.wishGroups)) { $0 }.map { Choice(kind: .wishes($0), count: $1.count) }
                .sorted { ($1.count, $0.title) < ($0.count, $1.title) }
            let blackFriday = items.count { $0.details.isBlackFriday }
            if blackFriday > 0 { result.append(Choice(kind: .blackFriday, count: blackFriday)) }
        }
        result += categories
        let retired = items.count { $0.status == "retired" }
        if retired > 0 { result.append(Choice(kind: .retired, count: retired)) }
        if !result.contains(where: { $0.kind == kind }) { result.append(Choice(kind: kind, count: 0)) }
        return result
    }
}

public enum GearGrouping: String, CaseIterable, Identifiable, Sendable {
    case room = "Room", category = "Category", none = "None"
    public var id: String { rawValue }
}

/// A titled part of the grid with its groups.
public struct GearSection: Identifiable, Equatable, Sendable {
    public struct Group: Identifiable, Equatable, Sendable {
        /// Empty when the section needs no second title.
        public let title: String
        public let items: [GearItem]
        public var id: String { title }
    }

    /// Empty for the ungrouped grid.
    public let title: String
    public let groups: [Group]
    public var id: String { title }
    public var count: Int { groups.reduce(0) { $0 + $1.items.count } }

    public static func sections(of shown: [GearItem], by grouping: GearGrouping, places: GearPlaces) -> [GearSection] {
        guard !shown.isEmpty else { return [] }
        switch grouping {
        case .none:
            return [GearSection(title: "", groups: [Group(title: "", items: shown)])]
        case .category:
            return Dictionary(grouping: shown, by: \.category)
                .map { GearSection(title: $0.capitalized, groups: [Group(title: "", items: $1)]) }
                .sorted { $0.title < $1.title }
        case .room:
            let homeless = shown.filter { places.room(of: $0).isEmpty }
            let rooms = Dictionary(grouping: shown.filter { !places.room(of: $0).isEmpty }) { places.room(of: $0).lowercased() }
                .values.map { GearSection(title: places.room(of: $0[0]), groups: groups(of: $0, places: places)) }
                .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            return rooms + (homeless.isEmpty ? [] : [GearSection(title: "No room", groups: groups(of: homeless, places: places))])
        }
    }

    /// One group per shelf, then the scanned furniture, then the rest.
    private static func groups(of items: [GearItem], places: GearPlaces) -> [Group] {
        var result = Dictionary(grouping: items.filter { places.shelf(of: $0) != nil }) { places.shelf(of: $0) ?? "" }
            // The shelf itself comes first.
            .map { shelf, items in Group(title: shelf, items: items.filter { $0.name == shelf } + items.filter { $0.name != shelf }) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let others = items.filter { places.shelf(of: $0) == nil }
        let furniture = others.filter { $0.scanObject != nil }, loose = others.filter { $0.scanObject == nil }
        if !furniture.isEmpty { result.append(Group(title: "Furniture", items: furniture)) }
        if !loose.isEmpty { result.append(Group(title: result.isEmpty ? "" : "Not in a shelf", items: loose)) }
        return result
    }
}
