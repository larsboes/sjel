import Foundation

public struct ItemDuplicate: Identifiable, Sendable, Equatable {
    public enum Reason: Sendable, Equatable { case sameCode, sameName, similarName }
    public let item: GearItem
    public let reason: Reason
    public var id: String { item.id }
}

/// Finds items that can describe the same thing as a new photo. Proposals only: the owner decides.
public struct ItemDuplicateMatcher: Sendable {
    /// The share of words that two names must have in common to be similar.
    static let similarName = 0.6
    /// Colours tell two items apart, so they do not count as common words.
    static let colors: Set<String> = ["black", "white", "navy", "blue", "grey", "gray", "olive", "green", "beige", "brown", "tan",
                                      "red", "burgundy", "yellow", "orange", "pink", "purple"]

    private struct Entry: Sendable {
        let item: GearItem
        let words: Set<String>
        let color: String?
    }
    private let entries: [Entry]

    public init(items: [GearItem]) {
        entries = items.map { Entry(item: $0, words: Self.words($0.name), color: Self.color($0.color, name: $0.name)) }
    }

    /// Best first: the same code, then the same name, then the most similar name.
    public func matches(name: String, brand: String = "", color: String = "", barcode: String = "", limit: Int = 3) -> [ItemDuplicate] {
        let words = Self.words(name), wanted = Self.color(color, name: name), folded = Self.fold(name), brand = Self.fold(brand)
        let code = barcode.trimmingCharacters(in: .whitespacesAndNewlines)
        return entries.compactMap { entry -> (ItemDuplicate, Double)? in
            if !code.isEmpty, entry.item.barcode == code { return (ItemDuplicate(item: entry.item, reason: .sameCode), 3) }
            if !folded.isEmpty, Self.fold(entry.item.name) == folded { return (ItemDuplicate(item: entry.item, reason: .sameName), 2) }
            // Two known codes, brands or colours that differ are two items.
            if !code.isEmpty, !entry.item.barcode.isEmpty { return nil }
            if !brand.isEmpty, !entry.item.brand.isEmpty, Self.fold(entry.item.brand) != brand { return nil }
            if let wanted, let known = entry.color, wanted != known { return nil }
            let score = Self.similarity(words, entry.words)
            return score >= Self.similarName ? (ItemDuplicate(item: entry.item, reason: .similarName), score) : nil
        }
        .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.item.name < $1.0.item.name }
        .prefix(limit).map(\.0)
    }

    /// True when both names read the same, whatever their case and accents.
    public static func sameName(_ a: String, _ b: String) -> Bool { !fold(a).isEmpty && fold(a) == fold(b) }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func words(_ name: String) -> Set<String> {
        Set(fold(name).split { !$0.isLetter && !$0.isNumber }.map(String.init)).subtracting(colors)
    }

    private static func color(_ value: String, name: String) -> String? {
        let known = (fold(value) + " " + fold(name)).split { !$0.isLetter }.map(String.init).first(where: colors.contains)
        return known == "gray" ? "grey" : known
    }

    private static func similarity(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let common = a.filter { word in b.contains { same(word, $0) } }.count + b.filter { word in a.contains { same(word, $0) } }.count
        return Double(common) / Double(a.count + b.count)
    }

    /// The notes use German and English names, so "Regal" and "Shelf" are the same word.
    private static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let kind = RoomObjectMatcher.furniture(named: a) else { return false }
        return kind == RoomObjectMatcher.furniture(named: b)
    }
}
