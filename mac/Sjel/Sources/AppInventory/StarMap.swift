import Foundation

/// The repositories that `security/stars.py` writes: starred, own, forked, contributed to or in use.
struct StarList: Decodable, Equatable, Sendable {
    struct Use: Decodable, Equatable, Sendable {
        /// A project such as `own/alpha`, or `Homebrew`, `uv` or `Pi`.
        let by: String
        let package: String
    }

    struct Pulls: Decodable, Equatable, Sendable {
        let merged: Int
        let open: Int
        let closed: Int

        var text: String {
            let parts = [(merged, "merged"), (open, "open"), (closed, "closed without a merge")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
            return parts.isEmpty ? "Commits, no pull request" : "Pull requests: " + parts.joined(separator: ", ")
        }
    }

    struct Repository: Decodable, Equatable, Identifiable, Sendable {
        var id: String { name }
        /// `owner/name`
        let name: String
        let description: String
        let language: String
        let topics: [String]
        let license: String
        let stars: Int
        /// ISO 8601, or empty.
        let pushed: String
        let archived: Bool
        let `private`: Bool
        /// Empty for a repository without my star.
        let starredAt: String
        let own: Bool
        /// The name of my fork, or empty.
        let fork: String
        let contributed: Pulls?
        let uses: [Use]
        /// The technology note that links to the repository, and its verdict.
        let technology: String
        let verdict: String
        /// The status in the tooling radar.
        let radar: String

        var shortName: String { name.split(separator: "/").last.map(String.init) ?? name }
        var isStarred: Bool { !starredAt.isEmpty }
        var isUsed: Bool { !uses.isEmpty }
        var url: URL? { URL(string: "https://github.com/\(name)") }

        /// Neutral maintenance reason for a repository in use that is archived or stale for two years.
        func maintenanceReason(now: Date = .now) -> String? {
            guard isUsed else { return nil }
            if archived { return "Archived" }
            if let pushedDate = try? Date(pushed, strategy: .iso8601),
               let cutoff = Calendar(identifier: .gregorian).date(byAdding: .year, value: -2, to: now),
               pushedDate <= cutoff {
                return "No push in 2 years"
            }
            return nil
        }

        /// True when each word is in the name, the description, a topic or the language.
        func matches(_ search: String) -> Bool {
            let text = ([name, description, language, technology] + topics).joined(separator: "\n")
            return search.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }

    struct PackageUse: Decodable, Equatable, Sendable {
        /// A project such as `own/alpha`, or `This Mac` for a global install.
        let by: String
        let version: String
    }

    /// Optional finding counts attached to a package in `stars.json`.
    struct Findings: Decodable, Equatable, Sendable {
        let urgent: Int?
        let critical: Int?
        let high: Int?
        let medium: Int?
        let low: Int?

        init(urgent: Int? = nil, critical: Int? = nil, high: Int? = nil, medium: Int? = nil, low: Int? = nil) {
            self.urgent = urgent
            self.critical = critical
            self.high = high
            self.medium = medium
            self.low = low
        }

        var urgentCount: Int { urgent ?? 0 }
        var totalCount: Int { (critical ?? 0) + (high ?? 0) + (medium ?? 0) + (low ?? 0) }
        var hasAny: Bool { urgentCount > 0 || totalCount > 0 }
    }

    /// One installed or declared package that `security/stars.py` optionally includes in `stars.json`.
    struct Package: Decodable, Equatable, Identifiable, Sendable {
        static let globalHost = "This Mac"
        static let knownKinds = ["npm", "pypi", "cargo", "go", "swift", "brew", "cask", "app", "uv", "pi", "obsidian", "vscode"]

        let id: String
        let name: String
        let kind: String
        let description: String
        let repository: String
        let uses: [PackageUse]
        let technology: String
        let verdict: String
        let findings: Findings?

        var kindLabel: String {
            switch kind {
            case "pypi": "PyPI"
            case "cargo": "Cargo"
            case "go": "Go"
            case "swift": "Swift"
            case "brew": "Homebrew"
            case "cask": "Cask"
            case "app": "App"
            case "pi": "Pi"
            case "obsidian": "Obsidian"
            case "vscode": "VS Code"
            default: kind
            }
        }

        /// Distinct non-empty versions across all uses, sorted.
        var versionsSummary: String {
            Array(Set(uses.map(\.version).filter { !$0.isEmpty })).sorted().joined(separator: ", ")
        }

        var hasFindings: Bool { findings?.hasAny ?? false }
        var urgentFindingCount: Int { findings?.urgentCount ?? 0 }
        var totalFindingCount: Int { findings?.totalCount ?? 0 }

        /// Distinct project names that use this package (excluding `This Mac`).
        var projects: [String] {
            var seen: Set<String> = [], order: [String] = []
            for use in uses where !use.by.isEmpty && use.by != Self.globalHost {
                if seen.insert(use.by).inserted { order.append(use.by) }
            }
            return order
        }

        var isGlobal: Bool { uses.contains { $0.by == Self.globalHost } }

        var usageSummary: String {
            let count = projects.count
            var parts: [String] = []
            if count == 1 {
                parts.append("Used in 1 project")
            } else if count > 1 {
                parts.append("Used in \(count) projects")
            }
            if isGlobal { parts.append(Self.globalHost) }
            return parts.isEmpty ? "Unused" : parts.joined(separator: " · ")
        }

        /// True when each word is in the name, description, kind, repository, technology or a project name.
        func matches(_ search: String) -> Bool {
            let text = ([name, kind, kindLabel, description, repository, technology, verdict, versionsSummary] + uses.map(\.by)).joined(separator: "\n")
            return search.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }

    static let currentSchema = 1

    let schemaVersion: Int
    let generated: String
    let repositories: [Repository]
    /// Optional array added to `stars.json` without changing `schema_version`.
    let packages: [Package]?

    var packageList: [Package] { packages ?? [] }

    /// Nil for a file that this version of the app cannot read.
    static func decode(_ data: Data) -> Self? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let list = try? decoder.decode(Self.self, from: data), list.schemaVersion == currentSchema else { return nil }
        return list
    }

    var date: Date? { try? Date(generated, strategy: .iso8601) }
}

/// Places repositories with similar words near each other. The same list always gives the same map.
///
/// The words are those of the name, the description and the topics (including compound phrases and bigrams),
/// weighted by smoothed TF-IDF. Each repository links to its strongest mutual/shared neighbors, Louvain
/// forms groups, and each group gets its own part of the map. Used-together and alternative links are added separately
/// so the drawing and inspector can explain every link.
struct StarMap: Equatable, Sendable {
    enum LinkKind: String, Equatable, Sendable, CaseIterable {
        case usedTogether
        case alternative
        case similar
    }

    struct Link: Equatable, Sendable {
        let a: Int
        let b: Int
        let weight: Double
        let kind: LinkKind
        /// The words that both repositories have, the strongest first.
        let words: [String]
        /// GitHub topics shared by both repositories.
        let sharedTopics: [String]
        /// Shared primary language, or empty.
        let sharedLanguage: String
        /// Project names (`use.by`) that use both repositories.
        let sharedProjects: [String]

        init(a: Int, b: Int, weight: Double, kind: LinkKind = .similar, words: [String] = [],
             sharedTopics: [String] = [], sharedLanguage: String = "", sharedProjects: [String] = []) {
            self.a = a
            self.b = b
            self.weight = weight
            self.kind = kind
            self.words = words
            self.sharedTopics = sharedTopics
            self.sharedLanguage = sharedLanguage
            self.sharedProjects = sharedProjects
        }

        /// Short explanation of why the two repositories are connected.
        var reason: String {
            var parts: [String] = []
            if !sharedProjects.isEmpty {
                let shown = sharedProjects.prefix(2).joined(separator: ", ")
                parts.append(sharedProjects.count > 2 ? "Same project: \(shown) +\(sharedProjects.count - 2)" : "Same project: \(shown)")
            }
            if kind == .alternative { parts.append("Named as alternative in Stack") }
            if !sharedTopics.isEmpty { parts.append("Topics: \(sharedTopics.prefix(3).joined(separator: ", "))") }
            let topicTokens = Set(sharedTopics.flatMap { topic in
                let parts = topic.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                return [topic.lowercased()] + parts + parts.map(WordWeights.stem)
            })
            let extraWords = words.filter { word in
                let lower = word.lowercased()
                if topicTokens.contains(lower) || topicTokens.contains(WordWeights.stem(lower)) { return false }
                let pieces = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
                return pieces.isEmpty || !pieces.allSatisfy { topicTokens.contains($0) || topicTokens.contains(WordWeights.stem($0)) }
            }
            if !extraWords.isEmpty { parts.append("Both: \(extraWords.prefix(3).joined(separator: ", "))") }
            if !sharedLanguage.isEmpty { parts.append("Language: \(sharedLanguage)") }
            return parts.joined(separator: " · ")
        }
    }

    struct Group: Equatable, Identifiable, Sendable {
        let id: Int
        let title: String
        let members: [Int]
        /// The middle of the members.
        let center: CGPoint
    }

    static let linksPerRepository = 4, minSimilarity = 0.14, minGroup = 4
    static let topicWeight = 3.0, nameWeight = 2.0, minDistance = 1.6
    /// The free border around a group. The gap between two groups is twice as wide and holds a title.
    static let groupMargin = 2.8
    static let louvainResolution = 1.15
    private static let fallbackGlobalUses: Set<String> = [
        "This Mac", "Homebrew", "uv", "Pi", "npm", "Cargo", "Obsidian", "Go", "Swift", "Cask", "App Store", "VS Code", "",
    ]

    let repositories: [StarList.Repository]
    /// Optional package list decoded alongside the repositories.
    let packages: [StarList.Package]
    /// Urgent finding counts summed per repository name from `packages`.
    let urgentFindings: [String: Int]
    /// Area name per technology note name (from `TechnologyStack`).
    let technologyAreas: [String: String]
    /// One place per repository, at least about `minDistance` apart.
    let places: [CGPoint]
    let links: [Link]
    /// Groups of at least `minGroup` repositories, the largest first.
    let groups: [Group]
    /// Empty without repositories.
    let bounds: CGRect

    init(_ repositories: [StarList.Repository], packages: [StarList.Package] = [], technologies: [TechnologyStack.Technology] = []) {
        let words = WordWeights(repositories)
        let similarLinks = Self.similarLinks(words, repositories: repositories)
        let membership = Self.communities(count: repositories.count, links: similarLinks)
        let places = Self.places(membership: membership, links: similarLinks)
        let relationLinks = Self.relationLinks(repositories: repositories, packages: packages,
                                               technologies: technologies, existing: similarLinks)
        self.repositories = repositories
        self.packages = packages
        var urgent: [String: Int] = [:]
        for pkg in packages where !pkg.repository.isEmpty && pkg.urgentFindingCount > 0 {
            urgent[pkg.repository, default: 0] += pkg.urgentFindingCount
        }
        urgentFindings = urgent
        var areas: [String: String] = [:]
        for tech in technologies where !tech.area.isEmpty {
            areas[tech.name] = tech.area
        }
        technologyAreas = areas
        self.links = (similarLinks + relationLinks).sorted { ($0.a, $0.b, $0.kind.rawValue) < ($1.a, $1.b, $1.kind.rawValue) }
        self.places = places
        let grouped = Dictionary(grouping: repositories.indices, by: { membership[$0] })
            .filter { $0.value.count >= Self.minGroup }
            .sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }
        let titles = words.uniqueTitles(for: grouped.map(\.value))
        groups = zip(grouped, titles).map { entry, title in
            let (id, members) = entry
            let sum = members.reduce(CGPoint.zero) { CGPoint(x: $0.x + places[$1].x, y: $0.y + places[$1].y) }
            return Group(id: id, title: title, members: members,
                         center: CGPoint(x: sum.x / CGFloat(members.count), y: sum.y / CGFloat(members.count)))
        }
        bounds = places.isEmpty ? .zero : places.dropFirst().reduce(CGRect(origin: places[0], size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    func index(of name: String) -> Int? { repositories.firstIndex { $0.name == name } }

    /// The group that contains a repository, or nil when it stands alone.
    func group(of index: Int) -> Group? { groups.first { $0.members.contains(index) } }

    /// Urgent finding count for one repository across its matched packages.
    func urgentFindingCount(for index: Int) -> Int {
        guard repositories.indices.contains(index) else { return 0 }
        return urgentFindings[repositories[index].name] ?? 0
    }

    /// All links touching one repository: used-together (most shared projects first), alternatives, then strongest similarity.
    func links(of index: Int) -> [Link] {
        func rank(_ kind: LinkKind) -> Int {
            switch kind {
            case .usedTogether: 0
            case .alternative: 1
            case .similar: 2
            }
        }
        return links.filter { $0.a == index || $0.b == index }
            .sorted {
                let first = rank($0.kind), second = rank($1.kind)
                if first != second { return first < second }
                if $0.sharedProjects.count != $1.sharedProjects.count { return $0.sharedProjects.count > $1.sharedProjects.count }
                if $0.weight != $1.weight { return $0.weight > $1.weight }
                return ($0.a, $0.b) < ($1.a, $1.b)
            }
    }

    /// The linked repositories of one repository, the most similar first.
    func neighbors(of index: Int) -> [(index: Int, words: [String])] {
        links.filter { ($0.a == index || $0.b == index) && $0.kind == .similar }
            .sorted { $0.weight > $1.weight }
            .map { ($0.a == index ? $0.b : $0.a, $0.words) }
    }

    // MARK: - Words

    /// Sorted, because the order of a dictionary changes per run, and the order of a sum changes its last digits.
    private static func sorted<Name: Comparable, Value>(_ values: [Name: Value]) -> [(name: Name, value: Value)] {
        values.map { (name: $0, value: $1) }.sorted { $0.name < $1.name }
    }

    /// The highest value first. The name decides between equal values.
    private static func ranked<Name: Comparable>(_ values: [Name: Double]) -> [(name: Name, value: Double)] {
        values.map { (name: $0, value: $1) }.sorted { $0.value == $1.value ? $0.name < $1.name : $0.value > $1.value }
    }

    private struct WordWeights {
        /// Weight per word/phrase, with length 1 for each repository.
        var vectors: [[String: Double]] = []
        /// The most common written form of each stem/phrase.
        var spelling: [String: String] = [:]
        /// The number of repositories with each word/phrase.
        var documents: [String: Int] = [:]

        /// Words that say nothing about the kind of software.
        static let ignored = Set("""
            the and for with that this from your you are can all any its our not but has have into over via per use used using based built build
            make made let get more most when while what which who how why where without within across also one two new simple easy fast free open
            source modern powerful official project library framework tool toolkit app application software platform support best like just other
            written designed run running runs work works way every them their about been than out off own only it an in of on to is as at by or be
            awesome list collection github repo repository star stars example demo template starter boilerplate hacktoberfest
            """.split(whereSeparator: \.isWhitespace).map { stem(String($0)) })

        static func stem(_ word: String) -> String {
            guard word.count > 3 else { return word }
            if word.hasSuffix("ies"), word.count > 4 { return String(word.dropLast(3)) + "y" }
            if word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us"), !word.hasSuffix("is") {
                return String(word.dropLast())
            }
            return word
        }

        static func words(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 && !$0.allSatisfy(\.isNumber) }
        }

        init(_ repositories: [StarList.Repository]) {
            var spellings: [String: [String: Double]] = [:]
            let counts = repositories.map { repository in
                var count: [String: Double] = [:]
                func addTokens(_ text: String, _ weight: Double, bigrams: Bool) {
                    let tokens = Self.words(text).filter { !Self.ignored.contains(Self.stem($0)) }
                    for token in tokens {
                        let stem = Self.stem(token)
                        count[stem, default: 0] += weight
                        spellings[stem, default: [:]][token, default: 0] += 1
                    }
                    if bigrams, tokens.count > 1 {
                        for index in 0..<(tokens.count - 1) {
                            let a = tokens[index], b = tokens[index + 1]
                            let key = "\(Self.stem(a)) \(Self.stem(b))"
                            count[key, default: 0] += weight * 0.8
                            spellings[key, default: [:]]["\(a) \(b)", default: 0] += 1
                        }
                    }
                }
                addTokens(repository.shortName, StarMap.nameWeight, bigrams: true)
                addTokens(repository.description, 1.0, bigrams: true)
                for topic in repository.topics {
                    let parts = Self.words(topic).filter { !Self.ignored.contains(Self.stem($0)) }
                    if parts.count > 1 {
                        let key = parts.map(Self.stem).joined(separator: " ")
                        count[key, default: 0] += StarMap.topicWeight * 1.3
                        spellings[key, default: [:]][parts.joined(separator: "-"), default: 0] += 1
                    }
                    for part in parts {
                        let stem = Self.stem(part)
                        count[stem, default: 0] += StarMap.topicWeight
                        spellings[stem, default: [:]][part, default: 0] += 1
                    }
                }
                return count
            }
            spelling = spellings.mapValues { StarMap.ranked($0)[0].name }
            for count in counts { for (word, _) in count { documents[word, default: 0] += 1 } }
            let total = Double(repositories.count)
            vectors = counts.map { count in
                let weights = StarMap.sorted(count).compactMap { word, times -> (String, Double)? in
                    guard let found = documents[word], found > 1 else { return nil }
                    let tf = 1 + log(times)
                    let idf = log((total + 1) / Double(found + 1)) + 1
                    return (word, tf * idf)
                }
                let length = sqrt(weights.reduce(0) { $0 + $1.1 * $1.1 })
                return length > 0 ? Dictionary(uniqueKeysWithValues: weights.map { ($0, $1 / length) }) : [:]
            }
        }

        /// Assigns distinct, representative titles to groups (largest first so big groups claim strong names first).
        func uniqueTitles(for groups: [[Int]]) -> [String] {
            var usedTitles: Set<String> = []
            var usedPrimary: Set<String> = []
            var result: [String] = []
            for members in groups {
                var weight: [String: Double] = [:], found: [String: Int] = [:]
                for member in members {
                    for (word, value) in vectors[member] {
                        weight[word, default: 0] += value
                        found[word, default: 0] += 1
                    }
                }
                let mcount = Double(members.count)
                var scores: [String: Double] = [:]
                for (word, value) in weight where (found[word] ?? 0) >= 2 {
                    let count = Double(found[word]!)
                    let coverage = count / mcount
                    let specificity = count / Double(documents[word]!)
                    let phraseBonus = word.contains(" ") ? 1.15 : 1.0
                    scores[word] = ((value / mcount) * pow(coverage, 0.75) * pow(specificity, 0.65) * phraseBonus * 10000).rounded()
                }
                let ranked = StarMap.ranked(scores)
                guard let top = ranked.first else {
                    result.append("Other")
                    continue
                }
                var pick1 = top
                for candidate in ranked {
                    if candidate.value < top.value * 0.55 { break }
                    if let label = spelling[candidate.name], !usedPrimary.contains(label) {
                        pick1 = candidate
                        break
                    }
                }
                let primaryLabel = spelling[pick1.name] ?? pick1.name
                let usedTokens = Set(pick1.name.split(separator: " ").map(String.init))
                var parts = [primaryLabel]
                for candidate in ranked where candidate.name != pick1.name {
                    if candidate.value < pick1.value * 0.45 { break }
                    let tokens = Set(candidate.name.split(separator: " ").map(String.init))
                    if tokens.isDisjoint(with: usedTokens), let label = spelling[candidate.name] {
                        parts.append(label)
                        break
                    }
                }
                var title = parts.joined(separator: " · ")
                if usedTitles.contains(title) {
                    for candidate in ranked where candidate.name != pick1.name {
                        let tokens = Set(candidate.name.split(separator: " ").map(String.init))
                        if tokens.isDisjoint(with: usedTokens), let label = spelling[candidate.name] {
                            let alt = "\(primaryLabel) · \(label)"
                            if !usedTitles.contains(alt) {
                                title = alt
                                break
                            }
                        }
                    }
                }
                usedPrimary.insert(primaryLabel)
                usedTitles.insert(title)
                result.append(title)
            }
            return result
        }
    }

    /// Each repository with its strongest mutual / shared-nearest-neighbor matches.
    private static func similarLinks(_ words: WordWeights, repositories: [StarList.Repository]) -> [Link] {
        var byWord: [String: [(Int, Double)]] = [:]
        for (index, vector) in words.vectors.enumerated() {
            for (word, weight) in vector { byWord[word, default: []].append((index, weight)) }
        }
        var rawTop: [[(other: Int, weight: Double)]] = []
        rawTop.reserveCapacity(words.vectors.count)
        for (index, vector) in words.vectors.enumerated() {
            var similarity: [Int: Double] = [:]
            for (word, weight) in sorted(vector) {
                for (other, otherWeight) in byWord[word]! where other != index {
                    similarity[other, default: 0] += weight * otherWeight
                }
            }
            rawTop.append(ranked(similarity).map { (other: $0.name, weight: $0.value) })
        }
        let topSets: [Set<Int>] = rawTop.map { raw in
            Set(raw.prefix(8).filter { $0.weight >= minSimilarity * 0.75 }.map(\.other))
        }
        var chosen: [[Int]: Link] = [:]
        for (index, raw) in rawTop.enumerated() {
            var candidates: [(score: Double, weight: Double, other: Int)] = []
            for entry in raw.prefix(linksPerRepository * 3) where entry.weight >= minSimilarity {
                let mutual = topSets[entry.other].contains(index) ? 1.0 : 0.0
                let shared = Double(topSets[index].intersection(topSets[entry.other]).count)
                let score = entry.weight * (1.0 + 0.35 * mutual + 0.05 * shared)
                candidates.append((score, entry.weight, entry.other))
            }
            candidates.sort { $0.score == $1.score ? $0.other < $1.other : $0.score > $1.score }
            for entry in candidates.prefix(linksPerRepository) {
                let a = min(index, entry.other), b = max(index, entry.other)
                let pair = [a, b]
                guard chosen[pair] == nil else { continue }
                var shared: [String: Double] = [:]
                for (word, own) in words.vectors[a] {
                    if let theirs = words.vectors[b][word] { shared[word] = own * theirs }
                }
                let sharedWords = ranked(shared).prefix(4).map { words.spelling[$0.name]! }
                let topicsA = Set(repositories[a].topics.map { $0.lowercased() })
                let topicsB = Set(repositories[b].topics.map { $0.lowercased() })
                let sharedTopics = topicsA.intersection(topicsB).sorted()
                let langA = repositories[a].language, langB = repositories[b].language
                let sharedLang = (!langA.isEmpty && langA.caseInsensitiveCompare(langB) == .orderedSame) ? langA : ""
                chosen[pair] = Link(a: a, b: b, weight: entry.weight, kind: .similar,
                                    words: sharedWords, sharedTopics: sharedTopics, sharedLanguage: sharedLang)
            }
        }
        return chosen.values.sorted { ($0.a, $0.b) < ($1.a, $1.b) }
    }

    /// Adds used-together links (shared projects) and alternative links (from `TechnologyStack.insteadOf`).
    private static func relationLinks(repositories: [StarList.Repository], packages: [StarList.Package],
                                      technologies: [TechnologyStack.Technology], existing: [Link]) -> [Link] {
        var result: [Link] = []
        let knownProjects: Set<String>? = packages.isEmpty ? nil : Set(
            packages.flatMap { $0.uses.map(\.by) }.filter { !$0.isEmpty && $0 != StarList.Package.globalHost }
        )
        func isProject(_ by: String) -> Bool {
            if let knownProjects { return knownProjects.contains(by) }
            return !fallbackGlobalUses.contains(by)
        }
        var usedPairs: [[Int]: Set<String>] = [:]
        var byProject: [String: [Int]] = [:]
        for (index, repo) in repositories.enumerated() {
            let projects = Set(repo.uses.map(\.by).filter(isProject))
            for project in projects { byProject[project, default: []].append(index) }
        }
        for project in byProject.keys.sorted() {
            let members = byProject[project]!.sorted()
            guard members.count > 1 else { continue }
            for i in 0..<members.count {
                for j in (i + 1)..<members.count {
                    let pair = [members[i], members[j]]
                    usedPairs[pair, default: []].insert(project)
                }
            }
        }
        let similarMap = Dictionary(uniqueKeysWithValues: existing.map { ([$0.a, $0.b], $0) })
        for pair in usedPairs.keys.sorted(by: { ($0[0], $0[1]) < ($1[0], $1[1]) }) {
            let projects = usedPairs[pair]!.sorted()
            let base = similarMap[pair]
            result.append(Link(a: pair[0], b: pair[1], weight: base?.weight ?? min(0.5 + 0.2 * Double(projects.count), 1.0),
                               kind: .usedTogether, words: base?.words ?? [], sharedTopics: base?.sharedTopics ?? [],
                               sharedLanguage: base?.sharedLanguage ?? "", sharedProjects: projects))
        }
        // Alternatives from `TechnologyStack.insteadOf`: match names to repository shortName or technology name.
        var byName: [String: [Int]] = [:]
        for (index, repo) in repositories.enumerated() {
            byName[repo.shortName.lowercased(), default: []].append(index)
            if !repo.technology.isEmpty { byName[repo.technology.lowercased(), default: []].append(index) }
        }
        var altPairs: Set<[Int]> = []
        for tech in technologies where !tech.insteadOf.isEmpty {
            let primary = Set(byName[tech.name.lowercased()] ?? [])
            guard !primary.isEmpty else { continue }
            for ref in tech.insteadOf {
                let others = Set(byName[ref.name.lowercased()] ?? [])
                for a in primary {
                    for b in others where a != b {
                        altPairs.insert([min(a, b), max(a, b)])
                    }
                }
            }
        }
        for pair in altPairs.sorted(by: { ($0[0], $0[1]) < ($1[0], $1[1]) }) {
            let base = similarMap[pair]
            result.append(Link(a: pair[0], b: pair[1], weight: base?.weight ?? 0.7, kind: .alternative,
                               words: base?.words ?? [], sharedTopics: base?.sharedTopics ?? [],
                               sharedLanguage: base?.sharedLanguage ?? ""))
        }
        return result
    }

    // MARK: - Groups

    /// The Louvain method: join the group that adds the most links inside groups, then treat each group as one node.
    private static func communities(count: Int, links: [Link]) -> [Int] {
        var result = Array(0..<count)
        var edges: [[Int: Double]] = Array(repeating: [:], count: count)
        for link in links {
            // The square lets one strong link count more than several weak ones.
            edges[link.a][link.b] = link.weight * link.weight
            edges[link.b][link.a] = link.weight * link.weight
        }
        while true {
            let ordered = edges.map { sorted($0) }
            let degree = ordered.map { $0.reduce(0) { $0 + $1.value } }
            let total = degree.reduce(0, +)
            guard total > 0 else { return result }
            var group = Array(edges.indices), groupDegree = degree, moved = false
            for _ in 0..<50 {
                var changed = false
                for node in edges.indices {
                    var toGroup: [Int: Double] = [:]
                    for (other, weight) in ordered[node] where other != node { toGroup[group[other], default: 0] += weight }
                    let old = group[node]
                    groupDegree[old] -= degree[node]
                    func gain(_ target: Int) -> Double {
                        (toGroup[target] ?? 0) - louvainResolution * groupDegree[target] * degree[node] / total
                    }
                    var best = old, bestGain = gain(old)
                    for (target, _) in sorted(toGroup) where gain(target) > bestGain + 1e-9 { (best, bestGain) = (target, gain(target)) }
                    groupDegree[best] += degree[node]
                    if best != old { group[node] = best; changed = true; moved = true }
                }
                if !changed { break }
            }
            guard moved else { return result }
            var number: [Int: Int] = [:]
            for id in group where number[id] == nil { number[id] = number.count }
            var merged: [[Int: Double]] = Array(repeating: [:], count: number.count)
            for node in edges.indices {
                for (other, weight) in ordered[node] { merged[number[group[node]]!][number[group[other]]!, default: 0] += weight }
            }
            result = result.map { number[group[$0]]! }
            edges = merged
        }
    }

    // MARK: - Places

    /// Arranges each group by itself, then puts the groups next to each other, the largest first. So groups never overlap.
    private static func places(membership: [Int], links: [Link]) -> [CGPoint] {
        var result = [CGPoint](repeating: .zero, count: membership.count)
        let clusters = Dictionary(grouping: membership.indices, by: { membership[$0] })
            .sorted { $0.value.count == $1.value.count ? $0.value[0] < $1.value[0] : $0.value.count > $1.value.count }
        var inside: [Int: [Link]] = [:], between: [Int: [Int: Double]] = [:]
        for link in links {
            let a = membership[link.a], b = membership[link.b]
            if a == b {
                inside[a, default: []].append(link)
            } else {
                between[a, default: [:]][b, default: 0] += link.weight
                between[b, default: [:]][a, default: 0] += link.weight
            }
        }
        var placed: [Int: Circle] = [:]
        for (id, members) in clusters {
            let shape = clusterShape(members, links: inside[id] ?? [])
            let reach = shape.map { hypot($0.x, $0.y) }.max() ?? 0
            let radius = reach + (members.count >= minGroup ? groupMargin : minDistance / 2)
            let related = sorted(between[id] ?? [:]).compactMap { other, weight in placed[other].map { ($0.center, weight) } }
            let taken = clusters.compactMap { other, _ in placed[other] }
            let center = freeCenter(radius: radius, taken: taken, near: related)
            placed[id] = Circle(center: center, radius: radius)
            for (member, place) in zip(members, shape) { result[member] = CGPoint(x: center.x + place.x, y: center.y + place.y) }
        }
        return result
    }

    private struct Circle {
        let center: CGPoint
        let radius: CGFloat
    }

    /// The nearest free place to the middle of the map and to the related groups. The map becomes wider than high, like its window.
    private static func freeCenter(radius: CGFloat, taken: [Circle], near related: [(CGPoint, Double)]) -> CGPoint {
        guard !taken.isEmpty else { return .zero }
        let total = related.reduce(0) { $0 + $1.1 }
        let target = related.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.0.x * $1.1 / total, y: $0.y + $1.0.y * $1.1 / total) }
        var best = CGPoint.zero, bestCost = CGFloat.infinity
        for start in [CGPoint.zero, target] {
            for step in 0..<96 {
                let angle = Double(step) * 2 * .pi / 96, dx = cos(angle), dy = sin(angle)
                // On this ray each circle blocks one interval. The first gap is the place.
                let blocked = taken.compactMap { circle -> (from: CGFloat, to: CGFloat)? in
                    let x = circle.center.x - start.x, y = circle.center.y - start.y
                    let along = x * dx + y * dy, across = x * dy - y * dx, reach = circle.radius + radius
                    guard abs(across) < reach else { return nil }
                    let half = (reach * reach - across * across).squareRoot()
                    return along + half > 0 ? (along - half, along + half) : nil
                }.sorted { $0.from < $1.from }
                var distance: CGFloat = 0
                for interval in blocked where interval.from <= distance { distance = max(distance, interval.to) }
                let place = CGPoint(x: start.x + dx * distance, y: start.y + dy * distance)
                let detour = total > 0 ? 0.35 * hypot(place.x - target.x, place.y - target.y) : 0
                let cost = hypot(place.x / 1.3, place.y * 1.3) + detour
                if cost < bestCost - 1e-6 { (best, bestCost) = (place, cost) }
            }
        }
        return best
    }

    /// Places the members of one group around zero. Links pull together, and all dots keep `minDistance`.
    private static func clusterShape(_ members: [Int], links: [Link]) -> [CGPoint] {
        let count = members.count
        guard count > 1 else { return [.zero] }
        let position = Dictionary(uniqueKeysWithValues: zip(members, 0...))
        let turn = Double.pi * (3 - 5.0.squareRoot())
        var x = (0..<count).map { Double($0).squareRoot() * cos(Double($0) * turn) }
        var y = (0..<count).map { Double($0).squareRoot() * sin(Double($0) * turn) }
        let steps = 120
        for step in 0..<steps {
            var forceX = x.map { -$0 * 0.35 }, forceY = y.map { -$0 * 0.35 }
            for a in 0..<count {
                for b in (a + 1)..<max(count, a + 1) {
                    let dx = x[a] - x[b], dy = y[a] - y[b], push = min(1.2 / (dx * dx + dy * dy + 0.01), 4)
                    forceX[a] += dx * push; forceY[a] += dy * push
                    forceX[b] -= dx * push; forceY[b] -= dy * push
                }
            }
            for link in links {
                guard let a = position[link.a], let b = position[link.b] else { continue }
                let pull = 0.3 + link.weight, dx = (x[a] - x[b]) * pull, dy = (y[a] - y[b]) * pull
                forceX[a] -= dx; forceY[a] -= dy
                forceX[b] += dx; forceY[b] += dy
            }
            let heat = 1.2 * (1 - Double(step) / Double(steps)) + 0.02
            for node in 0..<count {
                let length = max((forceX[node] * forceX[node] + forceY[node] * forceY[node]).squareRoot(), 1e-9)
                let move = min(length * 0.08, heat) / length
                x[node] += forceX[node] * move; y[node] += forceY[node] * move
            }
        }
        // Two dots on one place would hide each other.
        for _ in 0..<200 {
            var isApart = true
            for a in 0..<count {
                for b in (a + 1)..<max(count, a + 1) {
                    var dx = x[a] - x[b], dy = y[a] - y[b], distance = (dx * dx + dy * dy).squareRoot()
                    guard distance < minDistance else { continue }
                    let shift = (minDistance - distance + 0.01) / 2
                    if distance < 1e-6 { (dx, dy, distance) = (cos(Double(b)), sin(Double(b)), 1) }
                    x[a] += dx / distance * shift; y[a] += dy / distance * shift
                    x[b] -= dx / distance * shift; y[b] -= dy / distance * shift
                    isApart = false
                }
            }
            if isApart { break }
        }
        let middleX = x.reduce(0, +) / Double(count), middleY = y.reduce(0, +) / Double(count)
        return zip(x, y).map { CGPoint(x: $0 - middleX, y: $1 - middleY) }
    }
}
