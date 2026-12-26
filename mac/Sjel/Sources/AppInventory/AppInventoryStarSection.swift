import SjelKit
import SwiftUI

/// Which repositories the map keeps clear. The others turn faint.
enum StarFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case used = "In Use"
    case needsVerdict = "In Use, No Verdict"
    case unused = "Starred, Not in Use"
    case own = "Mine"
    case forked = "Forked"
    case contributed = "Contributed"
    case judged = "With a Verdict"
    var id: String { rawValue }

    func keeps(_ repository: StarList.Repository) -> Bool {
        let hasVerdict = !repository.verdict.isEmpty || !repository.radar.isEmpty
        return switch self {
        case .all: true
        case .used: repository.isUsed
        case .needsVerdict: repository.isUsed && !hasVerdict
        case .unused: repository.isStarred && !repository.isUsed
        case .own: repository.own
        case .forked: !repository.fork.isEmpty
        case .contributed: repository.contributed != nil
        case .judged: hasVerdict
        }
    }
}

extension AppInventoryScanner {
    /// `DEFAULT_OUT` in `security/stars.py`.
    static let starsFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/sjel/security/stars.json")

    static func loadStars(file: URL = starsFile) -> StarList? {
        (try? Data(contentsOf: file)).flatMap(StarList.decode)
    }

    /// Runs `security/stars.py`, which asks GitHub and writes the file. Returns an error text, or nil.
    static func updateStars() async -> String? {
        await runSecurityTool("stars.py")
    }
}

/// The Map view of the Stack tab: GitHub stars and everything in use, placed by what it is about.
extension AppInventoryView {
    var showsStarMap: Bool { tab == .stack && stackMode == .map }
    var usesStarData: Bool { tab == .stack && (stackMode == .map || stackMode == .curated || stackMode == .packages) }

    /// GitHub is asked once a day, or with Refresh.
    static let starsMaxAge: TimeInterval = 24 * 60 * 60

    func loadStars(refresh: Bool = false) async {
        guard !starsLoading else { return }
        starsLoading = true
        defer { starsLoading = false }
        if starMap == nil { await showSavedStars() }
        let isFresh = starsDate.map { Date.now.timeIntervalSince($0) < Self.starsMaxAge } ?? false
        guard refresh || starMap == nil || !isFresh else { return }
        starsError = await AppInventoryScanner.updateStars()
        guard starsError == nil else { return }
        if await !showSavedStars() { starsError = "Sjel cannot read the repository list. Install the current version of Sjel." }
    }

    @discardableResult
    private func showSavedStars() async -> Bool {
        let loaded = await Task.detached(priority: .userInitiated) {
            guard let list = AppInventoryScanner.loadStars() else { return (StarMap, Date?)?.none }
            let technologies = AppInventoryScanner.loadStack()?.technologies ?? []
            return (StarMap(list.repositories, packages: list.packageList, technologies: technologies), list.date)
        }.value
        guard let loaded else { return false }
        (starMap, starsDate) = loaded
        return true
    }

    var starSummary: String {
        guard let starMap else { return "Your GitHub stars and what you use, placed by topic." }
        let repositories = starMap.repositories
        let starred = repositories.count(where: \.isStarred), used = repositories.count(where: \.isUsed)
        let both = repositories.count { $0.isStarred && $0.isUsed }
        let pkgPart = starMap.packages.isEmpty ? "" : " · \(sjelCount(starMap.packages.count, "package"))"
        return "\(starred) starred · \(used) in use · \(both) both\(pkgPart)" + (starsDate.map { " · Updated \($0.formatted(.relative(presentation: .named)))" } ?? "")
    }

    @ViewBuilder
    var starCuratedContent: some View {
        if let starsError { noticeLine(starsError, systemImage: "exclamationmark.triangle.fill", tint: .red) }
        if let starMap {
            StarCuratedView(
                map: starMap,
                search: search,
                selectRepository: { name in
                    stackMode = .map
                    inspected = .repository(name)
                },
                openTechnology: {
                    stackMode = .list
                    navigator.open(.technology($0))
                },
                addToRadar: { radarSheetPrefill = $0 }
            )
        } else if starsLoading {
            loadingList("Reading your stars from GitHub…")
        } else if starsError == nil {
            emptyList("No curated list yet", "checklist", "Refresh to read your stars and verdicts.")
        }
    }

    @ViewBuilder
    var starPackagesContent: some View {
        if let starsError { noticeLine(starsError, systemImage: "exclamationmark.triangle.fill", tint: .red) }
        if let starMap {
            // Built once, because the triage reads every project and the list asks for each package.
            let steps = decisions.steps, evidence = snapshot.security?.evidence
            StarPackagesView(
                packages: starMap.packages,
                search: search,
                selectRepository: { name in
                    if starMap.index(of: name) != nil {
                        stackMode = .map
                        inspected = .repository(name)
                    } else if let url = URL(string: "https://github.com/\(name)") {
                        NSWorkspace.shared.open(url)
                    }
                },
                openTechnology: {
                    stackMode = .list
                    navigator.open(.technology($0))
                },
                decisionsForPackage: { SecurityDecisions.steps(steps, forPackages: [$0.id], evidence: evidence) },
                openDecision: { navigator.open(.decision($0)) }
            )
        } else if starsLoading {
            loadingList("Reading package list…")
        } else if starsError == nil {
            emptyList("No packages yet", "shippingbox", "Refresh to load stars.json.")
        }
    }

    @ViewBuilder
    var starMapContent: some View {
        if let starsError { noticeLine(starsError, systemImage: "exclamationmark.triangle.fill", tint: .red) }
        if let starMap {
            let found = Set(starMap.repositories.indices.filter { starMap.repositories[$0].matches(search) })
            let shown = found.filter { starFilter.keeps(starMap.repositories[$0]) }
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: 6) {
                        ForEach(StarFilter.allCases) { filter in
                            SjelChip(filter.rawValue, count: "\(found.count { filter.keeps(starMap.repositories[$0]) })", isSelected: starFilter == filter) {
                                starFilter = filter
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.never)
            ZStack {
                StarMapView(map: starMap, shown: shown, selected: selectedStar(in: starMap)) { index in
                    let item = index.map { InspectedItem.repository(starMap.repositories[$0].name) }
                    if let item, item != markedItem { inspect(item) } else { inspected = nil }
                }
                if shown.isEmpty { noSearchMatches.allowsHitTesting(false) }
            }
            .frame(minHeight: 320)
        } else if starsLoading {
            loadingList("Reading your stars from GitHub…")
        } else if starsError == nil {
            emptyList("No map yet", "circle.hexagongrid", "Refresh to read your stars from GitHub.")
        }
    }

    private func selectedStar(in map: StarMap) -> Int? {
        guard case .repository(let name) = markedItem else { return nil }
        return map.index(of: name)
    }

    // MARK: - Inspector

    @ViewBuilder
    func repositoryInspector(_ name: String) -> some View {
        if let starMap, let index = starMap.index(of: name) {
            let repository = starMap.repositories[index]
            let findingPackages = starMap.packages.filter { $0.repository == repository.name && $0.hasFindings }
            let steps = findingPackages.isEmpty ? [] : SecurityDecisions.steps(
                decisions.steps, forPackages: findingPackages.map(\.id), evidence: snapshot.security?.evidence
            )
            let urgent = starMap.urgentFindingCount(for: index)
            let totalFindings = findingPackages.reduce(0) { $0 + $1.totalFindingCount }
            let allLinks = starMap.links(of: index)
            let usedTogether = allLinks.filter { $0.kind == .usedTogether }
            let alternatives = allLinks.filter { $0.kind == .alternative }
            let primaryNeighbors = Set((usedTogether + alternatives).map { $0.a == index ? $0.b : $0.a })
            let similar = allLinks.filter { $0.kind == .similar && !primaryNeighbors.contains($0.a == index ? $0.b : $0.a) }
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                VStack(alignment: .leading, spacing: 2) {
                    inspectorTitle(repository.shortName)
                    Text(repository.name).font(.footnote).foregroundStyle(SjelText.secondary).textSelection(.enabled)
                }
                FinanceFlow(spacing: 6) {
                    if urgent > 0 {
                        badge("\(urgent) urgent", .red)
                    } else if totalFindings > 0 {
                        badge(sjelCount(totalFindings, "finding"), .secondary)
                    }
                    if repository.isUsed { badge("In use", .green) }
                    if repository.own { badge("Mine", .secondary) }
                    if !repository.verdict.isEmpty { badge(repository.verdict, .secondary) }
                    if !repository.radar.isEmpty { badge("Radar: \(repository.radar)", .secondary) }
                    if let reason = repository.maintenanceReason() {
                        badge(reason, .secondary)
                    } else if repository.archived {
                        badge("Archived", .orange)
                    }
                    if repository.private { badge("Private", .secondary) }
                }
                Text(repository.description.isEmpty ? "GitHub has no description of it." : repository.description)
                    .fixedSize(horizontal: false, vertical: true)
                inspectorActions {
                    if !steps.isEmpty {
                        StarDecisionButton(steps: steps, open: { navigator.open(.decision($0)) }) {
                            Text(steps.count == 1 ? "Open Decision" : "Open Decision…")
                        }
                    }
                    if let url = repository.url { Link("Open on GitHub", destination: url).buttonStyle(.glass) }
                    if !repository.technology.isEmpty {
                        Button("Show in Stack") {
                            stackMode = .list
                            navigator.open(.technology(repository.technology))
                        }
                    } else if repository.radar.isEmpty, !repository.own {
                        Button("Add to Radar…") {
                            radarSheetPrefill = .init(tool: repository.shortName, status: repository.isUsed ? "adopted" : "watching",
                                                      url: repository.url?.absoluteString ?? "")
                        }
                    }
                }
                if !repository.uses.isEmpty { inspectorSection("Used by") { starUses(repository.uses) } }
                if repository.contributed != nil || !repository.fork.isEmpty {
                    inspectorSection("My part") {
                        if let pulls = repository.contributed { Text(pulls.text) }
                        if !repository.fork.isEmpty, let url = URL(string: "https://github.com/\(repository.fork)") {
                            Link("Fork: \(repository.fork)", destination: url).buttonStyle(.sjelLink)
                        }
                    }
                }
                if !usedTogether.isEmpty { linkSection("Used together", links: usedTogether, current: index, in: starMap) }
                if !alternatives.isEmpty { linkSection("Alternatives", links: alternatives, current: index, in: starMap) }
                if !similar.isEmpty { linkSection("Similar", links: similar, current: index, in: starMap) }
                inspectorFacts([
                    ("Cluster", starMap.group(of: index)?.title ?? ""),
                    ("Language", repository.language), ("License", repository.license == "NOASSERTION" ? "Other" : repository.license),
                    ("Stars", repository.stars > 0 ? repository.stars.formatted() : ""),
                    ("Last push", Self.day(repository.pushed)), ("Starred", Self.day(repository.starredAt)),
                    ("Topics", repository.topics.joined(separator: ", ")),
                ])
            }
        } else {
            ContentUnavailableView("Repository not found", systemImage: "circle.hexagongrid", description: Text("The map does not have it."))
        }
    }

    private func linkSection(_ title: String, links: [StarMap.Link], current: Int, in starMap: StarMap) -> some View {
        inspectorSection(title) {
            ForEach(Array(links.prefix(8).enumerated()), id: \.offset) { _, link in
                let otherIndex = link.a == current ? link.b : link.a
                let other = starMap.repositories[otherIndex]
                VStack(alignment: .leading, spacing: 0) {
                    Button(other.shortName) { inspected = .repository(other.name) }.buttonStyle(.sjelLink).help(other.description)
                    if !link.reason.isEmpty {
                        Text(link.reason).font(.footnote).foregroundStyle(SjelText.secondary)
                    }
                }
            }
            if links.count > 8 {
                Text("and \(links.count - 8) more").font(.footnote).foregroundStyle(SjelText.secondary)
            }
        }
    }

    private static func day(_ text: String) -> String {
        (try? Date(text, strategy: .iso8601))?.formatted(date: .abbreviated, time: .omitted) ?? ""
    }

    /// A project links to its row. Homebrew, uv and Pi are plain text.
    private func starUses(_ uses: [StarList.Use]) -> some View {
        let order = uses.map(\.by).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return ForEach(order, id: \.self) { by in
            VStack(alignment: .leading, spacing: 0) {
                if projectsOverview?.projects.contains(where: { $0.name == by }) == true {
                    Button(by) { navigator.open(.project(by)) }.buttonStyle(.sjelLink)
                } else {
                    Text(by)
                }
                Text(uses.filter { $0.by == by }.map(\.package).joined(separator: ", ")).font(.footnote).foregroundStyle(SjelText.secondary)
            }
        }
    }
}
