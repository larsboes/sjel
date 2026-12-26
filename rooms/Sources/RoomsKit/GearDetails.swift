import Foundation
import SjelKit

/// The packing and wish fields of an item. `GearDraft` changes them.
public struct GearDetails: Sendable, Equatable {
    /// `ultralight`, `compact`, `medium`, `bulky`, `yes` or `no`. Empty when nobody decided.
    public var packable = ""
    /// `wearing`, `carry-on`, `main` or `checked`. Empty when nobody decided.
    public var packLocation = ""
    public var weightG: Int?
    public var tripTypes: [String] = []
    /// What the owner decided about a wish, in words.
    public var decision = ""
    public var nextStep = ""
    /// 1 is the next thing to buy. Nil or 0 is not in the queue.
    public var priority: Int?
    public var shopURL: URL?
    public var compareURL: URL?
    /// The names of the notes that collect wishes, such as a bathroom plan.
    public var wishGroups: [String] = []
    public var isBlackFriday = false

    public init() {}

    init(_ record: [String: RecordValue]) {
        let fields = record.compactMapValues(\.text)
        packable = Self.word(fields["packable"])
        packLocation = Self.word(fields["pack_location"])
        weightG = fields["weight_g"].flatMap { Double($0) }.map { Int($0.rounded()) }
        tripTypes = (record["trip_types"]?.words ?? []).map { $0.lowercased() }
        decision = Self.text(fields["purchase_decision"])
        nextStep = Self.text(fields["next"])
        priority = fields["priority"].flatMap { Int($0) }
        shopURL = Self.link(fields["shop_url"])
        compareURL = Self.link(fields["compare_url"])
        isBlackFriday = Self.word(fields["black_friday_review"]) == "true"
        wishGroups = (record["wish_groups"]?.words ?? []).map(RecordValue.linkTarget).filter { !$0.isEmpty }
    }

    public var isPackable: Bool { !["", "no", "false"].contains(packable) }
    public var isInBuyQueue: Bool { (priority ?? 0) > 0 }
    public var isDeferred: Bool { decision.lowercased().hasPrefix("deferred") }

    private static func text(_ value: String?) -> String {
        let value = (value ?? "").trimmingCharacters(in: .whitespaces)
        return value == "null" || value == "~" ? "" : value
    }
    private static func word(_ value: String?) -> String { text(value).lowercased() }
    /// Only a web address. A note must not be able to open something else.
    static func link(_ value: String?) -> URL? {
        URL(string: text(value)).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) && $0.host() != nil ? $0 : nil }
    }
}

/// The values of the details form. A save sends only what changed.
public struct GearDraft: Sendable, Equatable {
    public enum Failure: LocalizedError, Equatable {
        case notANumber(String), notALink(String)
        public var errorDescription: String? {
            switch self {
            case .notANumber(let field): "\(field) must be a whole number."
            case .notALink(let field): "\(field) must be a web address that starts with https."
            }
        }
    }

    public static let packableChoices = ["", "ultralight", "compact", "medium", "bulky", "yes", "no"]
    public static let locationChoices = ["", "wearing", "carry-on", "main", "checked"]

    public var status: String
    public var packable: String
    public var packLocation: String
    public var weight: String
    public var tripTypes: Set<String>
    public var decision: String
    public var nextStep: String
    public var priority: String
    public var shop: String
    public var compare: String

    public init(_ item: GearItem) {
        let details = item.details
        status = item.status
        packable = details.packable
        packLocation = details.packLocation
        weight = details.weightG.map(String.init) ?? ""
        tripTypes = Set(details.tripTypes)
        decision = details.decision
        nextStep = details.nextStep
        priority = details.priority.map(String.init) ?? ""
        shop = details.shopURL?.absoluteString ?? ""
        compare = details.compareURL?.absoluteString ?? ""
    }

    /// The changed fields. An empty text removes a field.
    public func changes(to item: GearItem) throws -> [String: RecordValue] {
        let old = GearDraft(item)
        var values: [String: RecordValue] = [:]
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        for (name, before, after) in [("status", old.status, status), ("packable", old.packable, packable),
                                      ("pack_location", old.packLocation, packLocation),
                                      ("purchase_decision", old.decision, decision), ("next", old.nextStep, nextStep)] where before != after {
            values[name] = .text(trimmed(after))
        }
        for (name, label, before, after) in [("shop_url", "Shop", old.shop, shop), ("compare_url", "Compare", old.compare, compare)] where before != after {
            let value = trimmed(after)
            if !value.isEmpty, GearDetails.link(value) == nil { throw Failure.notALink(label) }
            values[name] = .text(value)
        }
        for (name, label, before, after) in [("weight_g", "Weight", old.weight, weight), ("priority", "Priority", old.priority, priority)] where before != after {
            let value = trimmed(after)
            if !value.isEmpty, Int(value).map({ $0 >= 0 }) != true { throw Failure.notANumber(label) }
            values[name] = .text(value)
        }
        if old.tripTypes != tripTypes { values["trip_types"] = .words(tripTypes.sorted()) }
        return values
    }
}

public extension GearSection {
    /// The wishlist: what to buy next in its order, then what has a shop, then the rest by category.
    static func wishes(_ items: [GearItem]) -> [GearSection] {
        func section(_ title: String, _ items: [GearItem]) -> [GearSection] {
            items.isEmpty ? [] : [GearSection(title: title, groups: [Group(title: "", items: items)])]
        }
        let queue = items.filter(\.details.isInBuyQueue)
            .sorted { ($0.details.priority ?? 0, $0.name) < ($1.details.priority ?? 0, $1.name) }
        let open = items.filter { !$0.details.isInBuyQueue }
        let hasShop = { (item: GearItem) in
            !item.details.isDeferred && (item.details.shopURL != nil || item.details.compareURL != nil)
        }
        let rest = Dictionary(grouping: open.filter { !hasShop($0) }, by: \.category).sorted { $0.key < $1.key }
        return section("Buy Next", queue) + section("Watching", open.filter(hasShop)) + rest.flatMap { section($0.key.capitalized, $0.value) }
    }
}
