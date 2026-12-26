import Foundation

public struct ItemMatch: Identifiable, Sendable {
    public let item: GearItem
    /// Footprint difference in cm, orientation-free, plus half the height difference.
    public let differenceCM: Int
    public let categoryHint: Bool
    public var id: String { item.id }
}

public enum RoomObjectMatcher {
    /// Name fragments per RoomPlan category, in the languages the item notes use.
    public static let hints: [String: [String]] = [
        "Bed": ["bett", "bed"],
        "Sofa": ["sofa", "couch"],
        "Table": ["tisch", "table", "desk"],
        "Chair": ["stuhl", "chair"],
        "Storage": ["regal", "schrank", "kommode", "sideboard", "kallax", "lowboard", "shelf"],
        "Television": ["fernseher", "tv", "monitor"],
    ]

    /// The RoomPlan category of one lowercase word, such as "Storage" for "regal".
    /// A short hint must be the whole word, or "bedside" would be a bed.
    static func furniture(named word: String) -> String? {
        hints.keys.sorted().first { category in
            hints[category, default: []].contains { hint in hint.count > 3 ? word.contains(hint) : word == hint }
        }
    }

    /// True when a name says that the item holds other items, such as a shelf or a cupboard.
    public static func isStorage(_ name: String) -> Bool {
        name.lowercased().split { !$0.isLetter }.contains { furniture(named: String($0)) == "Storage" }
    }

    /// Fittings that belong to the flat, not to an item note. They get no suggestions.
    public static let fittings: Set<String> = ["Oven", "Refrigerator", "Stove", "Sink", "Toilet", "Bathtub",
                                        "Dishwasher", "WasherDryer", "Fireplace", "Stairs"]

    /// Owned items with a measured footprint, best first. Proposals only: nothing is
    /// linked until I pick one (the rule Sjel `interior` followed for RoomPlan matches).
    public static func suggestions(for object: ScanObject, items: [GearItem], limit: Int = 3) -> [ItemMatch] {
        guard !fittings.contains(object.category) else { return [] }
        let seen = [object.widthCM, object.depthCM].sorted()
        let words = hints[object.category] ?? []
        return items.compactMap { item -> ItemMatch? in
            guard item.status == "owned", item.scanObject == nil,
                  let width = item.widthCM, let depth = item.depthCM else { return nil }
            let known = [width, depth].sorted()
            var difference = abs(seen[0] - known[0]) + abs(seen[1] - known[1])
            if let height = item.heightCM { difference += abs(object.heightCM - height) / 2 }
            let hint = words.contains { item.name.localizedCaseInsensitiveContains($0) }
            return ItemMatch(item: item, differenceCM: difference, categoryHint: hint)
        }
        // A category hint counts as 40 cm, so size still decides between two beds.
        .sorted { ($0.differenceCM - ($0.categoryHint ? 40 : 0)) < ($1.differenceCM - ($1.categoryHint ? 40 : 0)) }
        .prefix(limit).map { $0 }
    }
}
