import Foundation
import SjelKit

/// Where a piece of clothing goes, from the head to the feet.
public enum OutfitLayer: String, CaseIterable, Identifiable, Sendable {
    case head, top, middle, outer, bottom, shoes, extra

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .head: "Head"
        case .top: "Top"
        case .middle: "Middle layer"
        case .outer: "Outer layer"
        case .bottom: "Trousers"
        case .shoes: "Shoes"
        case .extra: "Extras"
        }
    }
    public var symbol: String {
        switch self {
        case .head: "hat.widebrim"
        case .top: "tshirt"
        case .middle: "tshirt.fill"
        case .outer: "jacket"
        case .bottom: "hanger"
        case .shoes: "shoe"
        case .extra: "eyeglasses"
        }
    }
    /// An outfit without one of these is not finished.
    public static let needed: Set<OutfitLayer> = [.top, .bottom, .shoes]

    /// Read from the name, in English and German, because gear has only the category. The first match counts, so `rain jacket` is no top.
    private static let words: [(OutfitLayer, [String])] = [
        (.shoes, ["shoe", "sneaker", "boot", "sandal", "loafer", "slipper", "schuh", "stiefel", "sandale"]),
        (.outer, ["jacket", "coat", "parka", "anorak", "blazer", "poncho", "windbreaker", "jacke", "mantel", "sakko", "weste", "vest"]),
        (.middle, ["sweater", "hoodie", "pullover", "fleece", "cardigan", "sweatshirt", "jumper", "strickjacke", "pulli", "knit"]),
        (.bottom, ["trouser", "jeans", "pants", "shorts", "chino", "legging", "skirt", "joggers", "hose", "rock"]),
        (.head, ["cap", "beanie", "hat", "headband", "mütze", "hut", "stirnband"]),
        (.top, ["shirt", "tee", "polo", "tank", "blouse", "henley", "base layer", "hemd", "bluse", "top", "longsleeve"]),
    ]
    /// Clothes that no outfit shows.
    private static let hidden = ["underwear", "boxer", "brief", "sock", "bra", "socke", "unterhose", "unterwäsche", "pyjama", "pajama", "schlafanzug"]

    /// Nil for anything that is not worn or that an outfit does not show.
    public init?(_ item: GearItem) {
        guard item.category == "clothing" || item.category == "footwear" else { return nil }
        let name = item.name.lowercased()
        // Whole words or the end of a compound such as `Regenjacke`. `Capri` is no cap.
        let parts = name.split { !$0.isLetter }.map(String.init)
        func has(_ word: String) -> Bool { word.contains(" ") ? name.contains(word) : parts.contains { $0 == word || $0 == word + "s" || (word.count > 3 && $0.hasSuffix(word)) || (word.count > 4 && $0.hasPrefix(word)) } }
        guard !Self.hidden.contains(where: has) else { return nil }
        if item.category == "footwear" { self = .shoes } else { self = Self.words.first { $0.1.contains(where: has) }?.0 ?? .extra }
    }
}

/// A saved set of clothes, read from its record.
public struct Outfit: Identifiable, Equatable, Sendable {
    public let record: SharedRecord
    public let pieces: [GearItem]
    /// Pieces that are not in the gear any more.
    public let missing: Int
    public let occasion: String
    public let planned: Date?
    /// The days, the last one first.
    public let worn: [Date]
    public var id: String { record.id }
    public var name: String { record.name }

    public init(_ record: SharedRecord, items: [String: GearItem], calendar: Calendar = .current) {
        self.record = record
        let ids = record.fields["pieces"]?.words ?? []
        pieces = OutfitLayer.sorted(ids.compactMap { items[$0] })
        missing = ids.count - pieces.count
        occasion = record.fields["occasion"]?.text ?? ""
        planned = PlanDate.day(record.fields["planned"]?.text ?? "", calendar)
        worn = (record.fields["worn"]?.words ?? []).compactMap { PlanDate.day($0, calendar) }.sorted(by: >)
    }

    /// The values that add one day. The same day counts once.
    public func wearing(_ day: Date, calendar: Calendar = .current) -> [String: RecordValue] {
        let text = PlanDate.text(day: day, calendar), days = record.fields["worn"]?.words ?? []
        var values: [String: RecordValue] = days.contains(text) ? [:] : ["worn": .words((days + [text]).sorted())]
        if let planned, planned <= day { values["planned"] = .text("") }
        return values
    }
}

extension Outfit {
    /// The clothes that show a symbol. The pieces that were worn most come first, then the layers from the head to the feet.
    public static func withoutPhoto(_ items: [GearItem], outfits: [Outfit]) -> [GearItem] {
        var days: [String: Int] = [:]
        for outfit in outfits { for piece in outfit.pieces { days[piece.id, default: 0] += outfit.worn.count } }
        let missing = OutfitLayer.sorted(items.filter { $0.status == "owned" && $0.photoURL == nil && OutfitLayer($0) != nil })
        return missing.enumerated().sorted { a, b in
            let (x, y) = (days[a.element.id] ?? 0, days[b.element.id] ?? 0)
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
    }
}

extension OutfitLayer {
    static func sorted(_ items: [GearItem]) -> [GearItem] {
        items.enumerated().sorted { a, b in
            let (x, y) = (rank(a.element), rank(b.element))
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
    }
    private static func rank(_ item: GearItem) -> Int { OutfitLayer(item).flatMap { allCases.firstIndex(of: $0) } ?? allCases.count }
}

#if DEBUG
/// Invented clothes for tests and pictures.
public enum OutfitSample {
    public static func clothes() -> [SharedRecord] {
        [("Linen Shirt", "clothing", "white"), ("Striped Tee", "clothing", "navy"), ("Wool Sweater", "clothing", "grey"), ("Rain Jacket", "clothing", "yellow"), ("Wool Coat", "clothing", "black"),
         ("Dark Jeans", "clothing", "denim"), ("Chino Trousers", "clothing", "beige"), ("Swim Shorts", "clothing", "red"), ("White Sneakers", "footwear", "white"), ("Leather Boots", "footwear", "brown"),
         ("Beanie", "clothing", "green"), ("Running Socks", "clothing", "black")].map { name, category, color in
            SharedRecord(id: name.lowercased().replacing(" ", with: "-"), name: name, revision: "1", fields: ["status": "owned", "category": .text(category), "color": .text(color)])
        }
    }
}
#endif

/// Puts a set together from the clothes by rules that can say why. It uses no model and no network.
public struct OutfitAdvisor: Sendable {
    public enum Warmth: String, CaseIterable, Identifiable, Sendable {
        case cold, mild, warm
        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }
        public var symbol: String {
            switch self {
            case .cold: "snowflake"
            case .mild: "cloud.sun"
            case .warm: "sun.max"
            }
        }
        /// What is usual in the month in Central Europe. The owner changes it with one tap.
        public static func usual(_ date: Date, calendar: Calendar = .current) -> Warmth {
            switch calendar.component(.month, from: date) {
            case 6...8: .warm
            case 4, 5, 9, 10: .mild
            default: .cold
            }
        }
        var layers: [OutfitLayer] {
            switch self {
            case .cold: [.top, .middle, .outer, .bottom, .shoes]
            case .mild: [.top, .middle, .bottom, .shoes]
            case .warm: [.top, .bottom, .shoes]
            }
        }
    }
    public struct Suggestion: Equatable, Sendable {
        public let pieces: [GearItem]
        public let reasons: [String]
    }

    let closet: [OutfitLayer: [GearItem]]
    /// The last day of each piece, from the outfits that were worn.
    let lastWorn: [String: Date]
    public init(_ items: [GearItem], outfits: [Outfit]) {
        closet = Dictionary(grouping: items.filter { $0.status == "owned" }) { OutfitLayer($0) }.reduce(into: [:]) { if let layer = $1.key { $0[layer] = $1.value } }
        lastWorn = outfits.reduce(into: [:]) { days, outfit in
            guard let day = outfit.worn.first else { return }
            for piece in outfit.pieces { days[piece.id] = max(days[piece.id] ?? .distantPast, day) }
        }
    }

    public func pieces(_ layer: OutfitLayer) -> [GearItem] { closet[layer] ?? [] }
    /// False until each needed layer has a piece.
    public var isPossible: Bool { OutfitLayer.needed.allSatisfy { !pieces($0).isEmpty } }

    /// - Parameter turn: 0 is the first choice, and each next number another set.
    public func suggest(_ warmth: Warmth, rain: Bool = false, turn: Int = 0, now: Date = .now, calendar: Calendar = .current) -> Suggestion? {
        guard isPossible else { return nil }
        let week = calendar.date(byAdding: .day, value: -7, to: now)!
        var chosen: [GearItem] = [], colours: Set<String> = [], reasons: [String] = [], rested = true, dry = false
        var layers = warmth.layers
        if rain, !layers.contains(.outer) { layers.insert(.outer, at: layers.count - 2) }
        for (step, layer) in layers.enumerated() {
            var choices = pieces(layer)
            if choices.isEmpty { continue }
            func only(_ keep: (GearItem) -> Bool) { let left = choices.filter(keep); if !left.isEmpty { choices = left } }
            if layer == .bottom { only { Self.isShort($0) == (warmth == .warm) } }
            if layer == .outer, rain { only(Self.isRainproof); dry = choices.contains(where: Self.isRainproof) }
            // At most one strong colour, so the set stays calm.
            if !colours.isEmpty { only { Self.strongColour($0).map(colours.contains) ?? true } }
            let sorted = choices.sorted { (lastWorn[$0.id] ?? .distantPast, $0.name) < (lastWorn[$1.id] ?? .distantPast, $1.name) }
            // Each layer turns at its own speed, so the next set differs in more than one piece.
            let piece = sorted[(turn * (step + 1) + turn / max(1, sorted.count)) % sorted.count]
            if let colour = Self.strongColour(piece) { colours.insert(colour) }
            if let day = lastWorn[piece.id], day > week { rested = false }
            chosen.append(piece)
        }
        reasons.append(warmth == .cold ? "Three layers for the cold" : warmth == .mild ? "A layer to take off" : "Light, for a warm day")
        if rain, dry { reasons.append("A jacket for the rain") }
        if rested, !lastWorn.isEmpty { reasons.append("Nothing from the last week") }
        if colours.count == 1, let colour = colours.first { reasons.append("Calm colours around \(colour)") } else if colours.isEmpty, chosen.contains(where: { !$0.color.isEmpty }) { reasons.append("Calm colours") }
        return Suggestion(pieces: chosen, reasons: reasons)
    }

    private static let calm = ["black", "white", "grey", "gray", "navy", "beige", "cream", "brown", "denim", "khaki", "tan", "schwarz", "weiß", "weiss", "grau", "braun", "creme", "dunkelblau", "sand", "silver", "olive"]
    static func strongColour(_ item: GearItem) -> String? {
        let colour = item.color.lowercased()
        return colour.isEmpty || calm.contains(where: colour.contains) ? nil : colour
    }
    private static func isShort(_ item: GearItem) -> Bool { let name = item.name.lowercased(); return name.contains("short") || name.contains("kurze") }
    private static func isRainproof(_ item: GearItem) -> Bool { let name = item.name.lowercased(); return ["rain", "regen", "shell", "gore", "hardshell", "waterproof"].contains(where: name.contains) }
}
