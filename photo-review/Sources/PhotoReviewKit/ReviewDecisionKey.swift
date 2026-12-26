enum ReviewDecisionKey: String, CaseIterable {
    case keep = "k", hold = "h", later = "t", discard = "d", skip = "s"

    var mark: ReviewMark? {
        switch self {
        case .keep: .keep
        case .hold: .hold
        case .discard: .discard
        case .skip: .skip
        case .later: nil
        }
    }

    static func parse(_ characters: String, hasReviewLater: Bool) -> Self? {
        guard let key = Self(rawValue: characters.lowercased()), key != .later || hasReviewLater else { return nil }
        return key
    }

    static func legend(hasReviewLater: Bool) -> [ReviewShortcutItem] {
        allCases.filter { $0 != .later || hasReviewLater }.map {
            ReviewShortcutItem(key: $0.rawValue.uppercased(), label: $0.mark?.title ?? "Later")
        }
    }

    func next(in ids: [String], after index: Int, reviewed: (String) -> Bool) -> Int? {
        let next = ids.indices.dropFirst(index + 1).first { !reviewed(ids[$0]) }
        if next == nil && self == .later {
            return ids.indices.prefix(index).first { !reviewed(ids[$0]) }
        }
        return next
    }
}
