import Foundation

/// The names of trips, places, gear and projects: the answer of `GET /api/search`. The search runs on the device, so no typed text leaves it.
/// People are not in the answer.
public struct HomelabSearch: HomelabAnswer, Equatable {
    public static let path = "api/search", fileName = "search.json"

    public enum Kind: String, Sendable, CaseIterable { case action, page, trip, place, item, project }

    public struct Entry: Equatable, Sendable {
        public let kind: Kind
        public let title: String
        /// What tells two entries with the same title apart.
        public let detail: String
        /// The page in the web app, such as `/gear/lamp`.
        public let href: String
        /// More words that find it, such as the brand of an item.
        public let more: String

        /// The ID of the trip, place or item, or the name of the project.
        public var recordID: String {
            if kind == .project { return title }
            let last = href.split(separator: "/").last.map(String.init) ?? ""
            return last.removingPercentEncoding ?? last
        }
    }

    public let savedAt: Date
    public let entries: [Entry]

    /// Leaves out a kind that this app does not know, and the actions, which open forms of the web app and depend on the day.
    public static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self {
        let answer = try decode(Answer.self, schema: 1, from: data)
        return Self(savedAt: answer.saved_at, entries: answer.entries.compactMap(\.entry).filter { $0.kind != .action })
    }

    private struct Answer: Decodable { let saved_at: Date; let entries: [Row] }
    struct Row: Decodable {
        let kind, title, detail, href: String
        let more: String?
        var entry: Entry? { Kind(rawValue: kind).map { Entry(kind: $0, title: title, detail: detail, href: href, more: more ?? "") } }
    }

    public func find(_ search: String) -> [Found] { Self.find(entries, search) }
}

// MARK: Ranking

/// The same ranking as `web/src/lib/search/match.ts`. Both are tested with `web/test/phone/search-cases.json`.
extension HomelabSearch {
    public struct Found: Equatable, Sendable, Identifiable {
        public let kind: Kind
        public let entries: [Entry]
        public var id: Kind { kind }
        public init(kind: Kind, entries: [Entry]) { (self.kind, self.entries) = (kind, entries) }
    }

    private static let perKind = 6

    /// The kind with the best match comes first. Equal ones keep the order of `Kind`.
    static func find(_ entries: [Entry], _ search: String) -> [Found] {
        let words = plain(search).unicodeScalars.split(whereSeparator: isSpace).map(String.init)
        guard !words.isEmpty else { return [] }
        let whole = trimmed(plain(search))
        var ranked: [Kind: [(entry: Entry, rank: Int, order: Int)]] = [:]
        for (order, entry) in entries.enumerated() {
            if let rank = rank(entry, words, whole) { ranked[entry.kind, default: []].append((entry, rank, order)) }
        }
        return Kind.allCases.enumerated().compactMap { place, kind -> (best: Int, place: Int, found: Found)? in
            guard let list = ranked[kind]?.sorted(by: { one, other in
                if one.rank != other.rank { return one.rank < other.rank }
                return switch one.entry.title.compare(other.entry.title, options: .numeric, locale: Locale(identifier: "en")) {
                case .orderedAscending: true
                case .orderedDescending: false
                case .orderedSame: one.order < other.order
                }
            }) else { return nil }
            return (list[0].rank, place, Found(kind: kind, entries: list.prefix(perKind).map(\.entry)))
        }.sorted { ($0.best, $0.place) < ($1.best, $1.place) }.map(\.found)
    }

    /// 0 is the best. Nil when a word of the search is missing. It compares bytes, because a part of a letter can match in the browser too.
    private static func rank(_ entry: Entry, _ words: [String], _ whole: String) -> Int? {
        let title = plain(entry.title)
        if title.utf8.starts(with: whole.utf8) { return 0 }
        let starts = title.unicodeScalars.split { !isLetterOrNumber($0) }.map(String.init)
        if words.allSatisfy({ word in starts.contains { $0.utf8.starts(with: word.utf8) } }) { return 1 }
        if words.allSatisfy({ title.utf8.contains($0.utf8) }) { return 2 }
        let all = "\(title)\n\(plain(entry.detail))\n\(plain(entry.more))"
        return words.allSatisfy { all.utf8.contains($0.utf8) } ? 3 : nil
    }

    /// Without accents and in lower case.
    private static func plain(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.decomposedStringWithCompatibilityMapping.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: continue
            default: scalars.append(scalar)
            }
        }
        return String(scalars).lowercased()
    }

    private static func trimmed(_ text: String) -> String {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isSpace($0) }), let last = scalars.lastIndex(where: { !isSpace($0) }) else { return "" }
        return String(scalars[first...last])
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.isWhitespace }
    private static func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }
}
