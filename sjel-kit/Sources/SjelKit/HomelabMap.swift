import Foundation

/// How projects, tools and packages connect: the answer of `GET /api/map`. `web/README.md#map` owns the format.
/// It has no places and no sizes, so each app draws it in its own way.
public struct HomelabMap: HomelabAnswer, Equatable {
    public static let path = "api/map", fileName = "map.json"

    /// `mac` is this Mac with its global installs. `other` comes from a newer web app.
    public enum Kind: String, Sendable, CaseIterable { case project, mac, technology, package, other }
    /// A link reads from `from` to `to`: it uses, includes, connects to, or is used instead of the other one.
    public enum Relation: String, Sendable, CaseIterable { case connects, instead, uses, includes, other }

    public struct Node: Equatable, Sendable, Identifiable {
        /// Such as `project:own/app`.
        public let id: String
        public let kind: Kind
        public let label: String
        /// What it is for, or what kind of package it is.
        public let detail: String
        /// The area of a technology, the folder of a project or the kind of a package.
        public let group: String
        public let findings: Int
        public let urgent: Bool
    }

    /// The ends are places in `nodes`.
    public struct Link: Equatable, Sendable {
        public let from, to: Int
        public let relation: Relation
        /// No note states it.
        public let inferred: Bool
        /// The version that is in use, or empty.
        public let version: String
    }

    public let savedAt: Date
    public let sources: [HomelabSource]
    public let nodes: [Node]
    public let links: [Link]
    /// The answer as it came, for the web page. Empty for a map with fewer nodes.
    let json: Data
    /// The place of each ID in `nodes`, and the links of each node.
    private let places: [String: Int]
    private let around: [[Int]]

    init(savedAt: Date, sources: [HomelabSource], nodes: [Node], links: [Link], json: Data = Data()) {
        (self.savedAt, self.sources, self.nodes, self.links, self.json) = (savedAt, sources, nodes, links, json)
        places = Dictionary(nodes.enumerated().map { ($1.id, $0) }) { first, _ in first }
        var around = [[Int]](repeating: [], count: nodes.count)
        for (index, link) in links.enumerated() {
            around[link.from].append(index)
            around[link.to].append(index)
        }
        self.around = around
    }

    public static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self {
        let answer = try decode(Answer.self, schema: 1, from: data), nodes = answer.nodes.indices
        guard answer.links.allSatisfy({ nodes.contains($0.from) && nodes.contains($0.to) }) else { throw .unsupported }
        return Self(savedAt: answer.saved_at, sources: answer.sources, nodes: answer.nodes.map {
            Node(id: $0.id, kind: Kind(rawValue: $0.kind) ?? .other, label: $0.label, detail: $0.detail, group: $0.group, findings: $0.findings, urgent: $0.urgent)
        }, links: answer.links.map {
            Link(from: $0.from, to: $0.to, relation: Relation(rawValue: $0.relation) ?? .other, inferred: $0.inferred ?? false, version: $0.version ?? "")
        }, json: data)
    }

    private struct Answer: Decodable {
        struct Row: Decodable { let id, kind, label, detail, group: String; let findings: Int; let urgent: Bool }
        struct Ends: Decodable { let from, to: Int; let relation: String; let inferred: Bool?; let version: String? }
        let saved_at: Date
        let sources: [HomelabSource]
        let nodes: [Row]
        let links: [Ends]
    }

    public func node(_ id: String) -> Node? { places[id].map { nodes[$0] } }

    // MARK: Neighbours

    public struct Neighbour: Equatable, Sendable, Identifiable {
        public let node: Node
        public let inferred: Bool
        public let version: String
        public var id: String { node.id }
    }

    public struct NeighbourGroup: Equatable, Sendable, Identifiable {
        public enum Side: String, Sendable { case left, right }
        public let title: String
        /// Where the web app draws it.
        public let side: Side
        public let nodes: [Neighbour]
        public var id: String { title }
    }

    /// What a node connects to, by the rules of `focus` in `web/src/lib/server/map/map.ts`. The findings of a technology are those of all
    /// projects, also beside one project. Empty for an unknown ID.
    public func neighbours(of id: String) -> [NeighbourGroup] {
        guard let place = places[id] else { return [] }
        func group(_ title: String, _ side: NeighbourGroup.Side, _ keep: (Link, Int) -> Bool) -> NeighbourGroup {
            NeighbourGroup(title: title, side: side, nodes: pick(place, keep))
        }
        func isUser(_ link: Link, _ other: Int) -> Bool { nodes[other].kind == .project || nodes[other].kind == .mac }
        let groups: [NeighbourGroup]
        switch nodes[place].kind {
        case .project, .mac:
            let technologies = group("Technologies", .left) { nodes[$1].kind == .technology }, known = Set(technologies.nodes.map(\.id))
            // A package stands for itself only when its technology is not already there.
            groups = [technologies, group("Other packages", .right) { _, other in
                nodes[other].kind == .package && !around[other].contains { links[$0].relation == .includes && known.contains(nodes[links[$0].from].id) }
            }]
        case .technology:
            groups = [
                group("Works with", .left) { link, _ in link.relation == .connects },
                group("Instead of", .left) { link, _ in link.relation == .instead && link.from == place },
                group("Replaced by", .left) { link, _ in link.relation == .instead && link.to == place },
                group("Used in", .right, isUser),
                group("Packages", .right) { link, _ in link.relation == .includes }
            ]
        case .package: groups = [group("Part of", .left) { link, _ in link.relation == .includes }, group("Used in", .right, isUser)]
        case .other: groups = [group("Connects to", .left) { _, _ in true }]
        }
        return groups.filter { !$0.nodes.isEmpty }
    }

    /// The other ends of the links that `keep` accepts, once each.
    private func pick(_ place: Int, _ keep: (Link, Int) -> Bool) -> [Neighbour] {
        var order: [Int] = [], found: [Int: Neighbour] = [:]
        for index in around[place] {
            let link = links[index], other = link.from == place ? link.to : link.from
            guard keep(link, other) else { continue }
            let known = found[other]
            if known == nil { order.append(other) }
            let version = known?.version ?? ""
            found[other] = Neighbour(node: nodes[other], inferred: link.inferred && (known?.inferred ?? true), version: version.isEmpty ? link.version : version)
        }
        return sorted(order).compactMap { found[$0] }
    }

    /// Problems first, then what most others use, then the name. Equal ones stay in their order.
    private func sorted(_ indices: [Int]) -> [Int] {
        indices.enumerated().sorted { one, other in
            let (a, b) = (nodes[one.element], nodes[other.element])
            if a.urgent != b.urgent { return a.urgent }
            if (a.findings > 0) != (b.findings > 0) { return a.findings > 0 }
            let (left, right) = (around[one.element].count, around[other.element].count)
            if left != right { return left > right }
            return switch a.label.compare(b.label, locale: Locale(identifier: "en")) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: one.offset < other.offset
            }
        }.map(\.element)
    }

    // MARK: Filters

    /// The part of the map with these nodes and the links between them. It is a map again, so it also knows its neighbours.
    public func part(where keep: (Node) -> Bool) -> HomelabMap {
        var moved = [Int?](repeating: nil, count: nodes.count), kept: [Node] = []
        for (index, node) in nodes.enumerated() where keep(node) {
            moved[index] = kept.count
            kept.append(node)
        }
        return HomelabMap(savedAt: savedAt, sources: sources, nodes: kept, links: links.compactMap { link in
            guard let from = moved[link.from], let to = moved[link.to] else { return nil }
            return Link(from: from, to: to, relation: link.relation, inferred: link.inferred, version: link.version)
        }, json: kept.count == nodes.count ? json : Data())
    }

    /// Without the packages, because there are hundreds. Each one shows up beside what uses it.
    public var overview: HomelabMap { part { $0.kind != .package } }

    /// The best matches first: the name is the text, starts with it, contains it, or only the description does.
    public func search(_ text: String, limit: Int = 8) -> (nodes: [Node], count: Int) {
        let whole = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), matches = WordMatch(text)
        guard !whole.isEmpty else { return ([], 0) }
        var ranked = [[Int]](repeating: [], count: 6)
        for (index, node) in nodes.enumerated() where matches([node.label, node.detail, node.id]) {
            let label = node.label.lowercased()
            let rank = label == whole ? 0 : label.hasPrefix(whole) ? 1 : matches([label]) ? 2 : 3
            // A package of a technology comes after the technology.
            let isPart = node.kind == .package && around[index].contains { links[$0].relation == .includes }
            ranked[rank + (isPart ? 2 : 0)].append(index)
        }
        let all = ranked.flatMap(sorted)
        return (all.prefix(limit).map { nodes[$0] }, all.count)
    }
}

/// Every word must occur, in any order and in any of the texts, as in the lists of the web app.
struct WordMatch {
    private let words: [Substring]
    init(_ search: String) { words = search.lowercased().split(whereSeparator: \.isWhitespace) }
    func callAsFunction(_ texts: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let text = texts.joined(separator: "\n").lowercased()
        return words.allSatisfy { text.utf8.contains($0.utf8) }
    }
}
