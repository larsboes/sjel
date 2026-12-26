import Foundation
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// The repository map: its file, its groups and its places. All names are invented.
struct StarMapTests {
    static func repository(_ name: String, _ description: String = "", language: String = "Rust", topics: [String] = [], stars: Int = 1,
                           starred: Bool = true, own: Bool = false, fork: String = "", contributed: String = "null", uses: String = "",
                           technology: String = "", verdict: String = "", radar: String = "",
                           pushed: String = "2026-12-20T09:00:00Z", archived: Bool = false) -> String {
        """
        {"name": "\(name)", "description": "\(description)", "language": "\(language)", "topics": [\(topics.map { "\"\($0)\"" }.joined(separator: ","))],
         "license": "MIT", "stars": \(stars), "pushed": "\(pushed)", "archived": \(archived), "private": false,
         "starred_at": "\(starred ? "2026-12-01T10:00:00Z" : "")", "own": \(own), "fork": "\(fork)", "contributed": \(contributed), "uses": [\(uses)],
         "technology": "\(technology)", "verdict": "\(verdict)", "radar": "\(radar)"}
        """
    }

    static func package(_ id: String, name: String, kind: String, description: String = "", repository: String = "",
                        uses: String = "", technology: String = "", verdict: String = "", findings: String? = nil) -> String {
        let findingsPart = findings.map { #", "findings": \#($0)"# } ?? ""
        return """
        {"id": "\(id)", "name": "\(name)", "kind": "\(kind)", "description": "\(description)",
         "repository": "\(repository)", "uses": [\(uses)], "technology": "\(technology)", "verdict": "\(verdict)"\(findingsPart)}
        """
    }

    static func list(_ repositories: [String], packages: [String]? = nil, version: Int = 1) -> Data {
        let pkgPart = packages.map { #", "packages": [\#($0.joined(separator: ","))]"# } ?? ""
        return Data(#"{"schema_version": \#(version), "generated": "2026-12-22T21:00:00+01:00", "repositories": [\#(repositories.joined(separator: ","))]\#(pkgPart)}"#.utf8)
    }

    static let use = #"{"by": "own/alpha", "package": "npm:potter"}"#

    static let samplePackages = [
        package("npm:react", name: "react", kind: "npm", description: "UI library for web interfaces", repository: "facebook/react",
                uses: #"{"by": "own/alpha", "version": "19.2.0"}, {"by": "own/beta", "version": "19.1.0"}"#, technology: "React", verdict: "adopt",
                findings: #"{"urgent": 1, "critical": 0, "high": 1, "medium": 2}"#),
        package("pypi:ruff", name: "ruff", kind: "pypi", description: "Fast Python linter and formatter", repository: "astral-sh/ruff",
                uses: #"{"by": "own/alpha", "version": "0.9.0"}, {"by": "This Mac", "version": "0.9.0"}"#, technology: "Ruff", verdict: "adopt",
                findings: #"{}"#),
        package("brew:ripgrep", name: "ripgrep", kind: "brew", description: "Search text recursively", repository: "clay/bowl0",
                uses: #"{"by": "This Mac", "version": "14.1.0"}"#, technology: "", verdict: "",
                findings: #"{"high": 1, "medium": 1}"#),
    ]

    static let sampleTechnologies: [TechnologyStack.Technology] = [
        TechnologyStack.Technology(name: "Pottery", note: "Knowledge/Technologies/Pottery", hasNote: true, area: "Ceramics",
                                   use: "shape clay", because: "", where: "", verdict: "adopt", proposed: false,
                                   insteadOf: [.init(name: "bowl1", inferred: false)], connectsTo: [], packages: [], links: [],
                                   installed: "", projects: [], findings: []),
    ]

    /// Three kinds of repositories, and one that is like no other.
    static let mixed = (0..<8).map {
        repository("clay/bowl\($0)", "Shapes pottery bowls number\($0)", topics: ["pottery", "wheel"],
                   uses: $0 == 0 ? use : "", technology: $0 == 0 ? "Pottery" : "", verdict: $0 == 0 ? "adopt" : "")
    }
    + (0..<6).map { repository("sea/boat\($0)", "Sails across an ocean", topics: ["sailing"], uses: $0 == 0 ? use : "") }
    + (0..<5).map { repository("sky/kite\($0)", "Wind flying", topics: ["kites"], own: $0 == 0) }
    + [repository("odd/one", "Unrelated")]

    static func map(_ repositories: [String], packages: [String]? = nil,
                    technologies: [TechnologyStack.Technology] = []) throws -> StarMap {
        let list = try #require(StarList.decode(list(repositories, packages: packages)))
        return StarMap(list.repositories, packages: list.packageList, technologies: technologies)
    }

    @Test func decodesTheFileOfTheTool() throws {
        let data = Self.list([Self.repository("clay/potter", contributed: #"{"merged": 2, "open": 0, "closed": 1}"#, uses: Self.use)])
        let list = try #require(StarList.decode(data)), potter = try #require(list.repositories.first)
        #expect(potter.shortName == "potter" && potter.isUsed && potter.isStarred)
        #expect(potter.contributed?.text == "Pull requests: 2 merged, 1 closed without a merge")
        #expect(StarList.Pulls(merged: 0, open: 0, closed: 0).text == "Commits, no pull request")
        #expect(list.packages == nil && list.packageList.isEmpty)
        #expect(list.date != nil)
        #expect(StarList.decode(Self.list([], version: 2)) == nil)
    }

    @MainActor @Test func decodesOptionalPackagesArrayAndFilters() throws {
        let list = try #require(StarList.decode(Self.list([Self.repository("clay/potter")], packages: Self.samplePackages)))
        #expect(list.packageList.count == 3)
        let react = try #require(list.packageList.first { $0.id == "npm:react" })
        #expect(react.kindLabel == "npm" && react.projects == ["own/alpha", "own/beta"] && !react.isGlobal)
        #expect(react.usageSummary == "Used in 2 projects" && react.versionsSummary == "19.1.0, 19.2.0")
        #expect(react.urgentFindingCount == 1 && react.totalFindingCount == 3 && react.hasFindings)
        #expect(react.matches("ui react own/beta 19.2.0"))
        let ruff = try #require(list.packageList.first { $0.id == "pypi:ruff" })
        #expect(ruff.kindLabel == "PyPI" && ruff.isGlobal && ruff.usageSummary == "Used in 1 project · This Mac")
        #expect(!ruff.hasFindings && ruff.urgentFindingCount == 0 && ruff.totalFindingCount == 0)
        let rg = try #require(list.packageList.first { $0.id == "brew:ripgrep" })
        #expect(rg.kindLabel == "Homebrew" && rg.projects.isEmpty && rg.isGlobal && rg.usageSummary == "This Mac")
        #expect(rg.hasFindings && rg.urgentFindingCount == 0 && rg.totalFindingCount == 2)
        #expect(StarPackagesView.filter(list.packageList, states: [.withFindings]).map(\.name) == ["react", "ripgrep"])
        #expect(StarPackagesView.filter(list.packageList, states: [.noVerdict]).map(\.name) == ["ripgrep"])
        #expect(StarPackagesView.availableKinds(in: list.packageList) == ["npm", "pypi", "brew"])
        #expect(StarPackagesView.availableProjects(in: list.packageList) == ["own/alpha", "own/beta", "This Mac"])
    }

    @Test func similarRepositoriesFormGroupsWithTheirWords() throws {
        let map = try Self.map(Self.mixed)
        #expect(map.groups.map(\.members.count) == [8, 6, 5])
        #expect(map.groups[0].title.contains("pottery") || map.groups[0].title.contains("wheel"))
        for group in map.groups { #expect(Set(group.members.map { map.repositories[$0].name.prefix(3) }).count == 1) }
        #expect(Set(map.groups.map(\.title)).count == map.groups.count, "group titles are unique")
        let bowl = try #require(map.index(of: "clay/bowl0")), neighbors = map.neighbors(of: bowl)
        #expect(!neighbors.isEmpty)
        #expect(neighbors.allSatisfy { map.repositories[$0.index].name.hasPrefix("clay/") && !$0.words.isEmpty })
        #expect(map.neighbors(of: try #require(map.index(of: "odd/one"))).isEmpty)
    }

    @Test func linksExplainUsedTogetherAlternativesAndSimilarity() throws {
        let map = try Self.map(Self.mixed, packages: Self.samplePackages, technologies: Self.sampleTechnologies)
        let bowl0 = try #require(map.index(of: "clay/bowl0"))
        let links = map.links(of: bowl0)
        let used = links.filter { $0.kind == .usedTogether }
        #expect(used.count == 1 && used[0].sharedProjects == ["own/alpha"] && used[0].reason.contains("Same project: own/alpha"))
        let alt = links.filter { $0.kind == .alternative }
        #expect(alt.count == 1 && alt[0].reason.contains("Named as alternative in Stack"))
        let sim = links.filter { $0.kind == .similar }
        #expect(!sim.isEmpty && sim.allSatisfy { $0.reason.contains("Topics: pottery, wheel") && !$0.reason.contains("Both: pottery") && $0.reason.contains("Language: Rust") })
    }

    @Test func usedTogetherRespectsPackagesAndFallbackInstallers() throws {
        let installerUse = #"{"by": "Obsidian", "package": "obsidian:x"}"#
        let unknownInstaller = #"{"by": "CustomInstaller", "package": "custom:x"}"#
        let repos = (0..<9).map {
            Self.repository("p/r\($0)", "Tool \($0)", uses: "\(Self.use), \(installerUse), \(unknownInstaller)")
        }
        // With packages listing only own/alpha: Obsidian and CustomInstaller are ignored, and all 8 pairs for r0 exist (no cutoff).
        let withPackages = try Self.map(repos, packages: [
            Self.package("npm:x", name: "x", kind: "npm", uses: #"{"by": "own/alpha", "version": "1.0"}"#),
        ])
        let r0 = try #require(withPackages.index(of: "p/r0"))
        let usedWithPkg = withPackages.links(of: r0).filter { $0.kind == .usedTogether }
        #expect(usedWithPkg.count == 8 && usedWithPkg.allSatisfy { $0.sharedProjects == ["own/alpha"] })
        // Without packages: fallback list ignores Obsidian.
        let withoutPackages = try Self.map([
            Self.repository("a/one", uses: installerUse),
            Self.repository("a/two", uses: installerUse),
        ])
        #expect(withoutPackages.links.filter { $0.kind == .usedTogether }.isEmpty)
    }

    @MainActor @Test func curatedFiltersSeparateChosenUnjudgedAndAlternatives() throws {
        let map = try Self.map(Self.mixed, technologies: Self.sampleTechnologies)
        let all = Array(map.repositories.indices)
        let chosen = all.filter { StarCuratedView.Filter.chosen.keeps(map.repositories[$0]) }
        let needsVerdict = all.filter { StarCuratedView.Filter.needsVerdict.keeps(map.repositories[$0]) }
        let starredNotUsed = all.filter { StarCuratedView.Filter.starredNotUsed.keeps(map.repositories[$0]) }
        #expect(chosen.count == 1 && map.repositories[chosen[0]].name == "clay/bowl0")
        #expect(needsVerdict.count == 1 && map.repositories[needsVerdict[0]].name == "sea/boat0")
        #expect(!starredNotUsed.isEmpty && starredNotUsed.allSatisfy { !map.repositories[$0].isUsed && map.repositories[$0].verdict.isEmpty })
        let groups = StarCuratedView.purposeGroups(indices: all, in: map)
        #expect(groups.first?.title == "Ceramics" && groups.first?.hasChosen == true && groups.first?.indices.count == 8)
        let ceramics = try #require(groups.first)
        #expect(StarCuratedView.visibleIndices(in: ceramics, expanded: false).count == 6, "1 chosen + 5 starred-only")
        #expect(StarCuratedView.visibleIndices(in: ceramics, expanded: true).count == 8)
    }

    @Test func fiveHundredRepositoriesLayOutQuickly() throws {
        let topics = [["pottery", "wheel"], ["sailing", "ocean"], ["kites", "wind"], ["baking", "bread"], ["climbing", "rope"],
                      ["audio", "synth"], ["camera", "lens"], ["garden", "soil"], ["cycling", "frame"], ["chess", "engine"]]
        let repos = (0..<500).map { index in
            let pair = topics[index % topics.count]
            return Self.repository("org\(index % 10)/tool\(index)", "Tool for \(pair[0]) and \(pair[1]) number\(index % 17)", topics: pair)
        }
        let clock = ContinuousClock()
        let decoded = try #require(StarList.decode(Self.list(repos))).repositories
        var map: StarMap?
        let elapsed = clock.measure { map = StarMap(decoded) }
        #expect(map?.places.count == 500)
        #expect(elapsed < .seconds(2), "500-repo layout took \(elapsed)")
        print("BENCHMARK 500 repos: \(elapsed)")
    }

    @Test func theMapIsStableAndNoDotHidesAnother() throws {
        let map = try Self.map(Self.mixed)
        #expect(try map == Self.map(Self.mixed))
        for a in map.places.indices {
            #expect(map.places[a].x.isFinite && map.places[a].y.isFinite)
            for b in 0..<a { #expect(hypot(map.places[a].x - map.places[b].x, map.places[a].y - map.places[b].y) > StarMap.minDistance * 0.9) }
        }
        // No dot of another group is inside the circle of a group.
        for group in map.groups {
            let reach = group.members.map { distance(group.center, map.places[$0]) }.max() ?? 0
            for other in map.places.indices where !group.members.contains(other) {
                #expect(distance(group.center, map.places[other]) > reach + StarMap.groupMargin)
            }
        }
        // A group stays together: its members are nearer to its middle than to the middle of another group.
        for group in map.groups {
            for member in group.members {
                let nearest = map.groups.min { distance($0.center, map.places[member]) < distance($1.center, map.places[member]) }
                #expect(nearest?.id == group.id)
            }
        }
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    @Test(arguments: [0, 1, 2]) func aSmallListIsNoProblem(count: Int) throws {
        let map = try Self.map((0..<count).map { Self.repository("a/same\($0)", "same text") })
        #expect(map.places.count == count && map.groups.isEmpty)
    }

    @Test func eachFilterKeepsItsRepositories() throws {
        let list = try #require(StarList.decode(Self.list([
            Self.repository("a/star"), Self.repository("a/used", starred: false, uses: Self.use), Self.repository("a/both", uses: Self.use),
            Self.repository("me/own", starred: false, own: true), Self.repository("a/fork", starred: false, fork: "me/fork"),
            Self.repository("a/pull", starred: false, contributed: #"{"merged": 1, "open": 0, "closed": 0}"#), Self.repository("a/note", verdict: "adopt"),
        ])))
        func kept(_ filter: StarFilter) -> [String] { list.repositories.filter(filter.keeps).map(\.shortName) }
        #expect(kept(.all).count == 7)
        #expect(kept(.used) == ["used", "both"])
        #expect(kept(.needsVerdict) == ["used", "both"])
        #expect(kept(.unused) == ["star", "note"])
        #expect(kept(.own) == ["own"] && kept(.forked) == ["fork"] && kept(.contributed) == ["pull"] && kept(.judged) == ["note"])
    }

    @Test func searchFindsByTopicAndLanguage() throws {
        let map = try Self.map(Self.mixed)
        #expect(map.repositories.filter { $0.matches("rust SAILING") }.count == 6)
        #expect(map.repositories.filter { $0.matches("sailing pottery") }.isEmpty)
    }

    @Test func maintenanceReasonMarksOnlyUsedArchivedOrStaleRepositories() throws {
        let now = try #require(try? Date("2026-12-23T00:00:00Z", strategy: .iso8601))
        let list = try #require(StarList.decode(Self.list([
            Self.repository("a/used-archived", uses: Self.use, archived: true),
            Self.repository("a/used-stale", uses: Self.use, pushed: "2024-12-22T00:00:00Z"),
            Self.repository("a/used-fresh", uses: Self.use, pushed: "2026-06-01T00:00:00Z"),
            Self.repository("a/unused-archived", archived: true),
            Self.repository("a/unused-stale", pushed: "2022-01-01T00:00:00Z"),
        ])))
        #expect(list.repositories[0].maintenanceReason(now: now) == "Archived")
        #expect(list.repositories[1].maintenanceReason(now: now) == "No push in 2 years")
        #expect(list.repositories[2].maintenanceReason(now: now) == nil)
        #expect(list.repositories[3].maintenanceReason(now: now) == nil)
        #expect(list.repositories[4].maintenanceReason(now: now) == nil)
    }

    @Test func packageFindsItsSecurityDecisions() async throws {
        func project(_ name: String, package: String, ecosystem: String, latest: String = "2.0.0", route: UpdateRoute = .you) -> DeveloperProjectItem {
            DeveloperProjectItem(
                name: name, displayName: name, group: "own", policy: "auto", path: "/tmp/\(name)",
                isSubproject: false, ecosystems: [ecosystem], branch: "main", dirtyCount: 0, aheadCount: 0,
                lastCommit: "2026-12-20", securityVerdict: "", securityNote: "",
                securityUpdateCount: 1, routineUpdateCount: 0,
                updates: [ProjectPackageUpdate(
                    package: package, current: "1.0.0", latest: latest, ecosystem: ecosystem,
                    kind: "security", severity: "high", vuln: "CVE-2026-0001", route: route, reason: "manual"
                )],
                upgradeCommand: "", updateCheckNote: ""
            )
        }
        let digestJSON = #"""
        {
          "schema_version": 2,
          "generation": "g1",
          "scope_times": {},
          "scan_errors": 0,
          "status": "attention",
          "headline": "test",
          "should_notify": false,
          "actionable_count": 2,
          "auto_harden_candidates": [],
          "suppressed_total": 0,
          "untriaged_public_repo_secrets": 0,
          "action_items": [
            {"id": "d-brew", "target": "brew/ripgrep", "title": "ripgrep outdated", "why": "vuln", "action_command": "", "score": 50, "hard_gate": false, "auto_fixable": true},
            {"id": "d-app", "target": "own/alpha", "title": "Finding in own/alpha", "why": "vuln", "action_command": "", "score": 60, "hard_gate": true, "auto_fixable": false}
          ],
          "left_out": []
        }
        """#
        let digest = try #require(SecurityDigestSummary.decode(Data(digestJSON.utf8)))
        let scan = SecurityScanSummary(scanned: "2026-12-23T00:00:00", digest: digest)
        let overview = ProjectsOverviewSnapshot(
            checkedLiveUpdates: false,
            projects: [
                project("own/alpha", package: "react", ecosystem: "npm"),
                project("own/beta", package: "zod", ecosystem: "npm"),
                project("own/gamma", package: "zod", ecosystem: "security", latest: "3.0.0"),
                project("own/delta", package: "hiddenpkg", ecosystem: "npm", route: .snoozed),
            ]
        )
        let decisions = SecurityDecisions(scan: scan, projects: overview, autopilot: nil)

        func ids(_ packages: String..., evidence: SecurityEvidence? = nil) -> [String] {
            SecurityDecisions.steps(decisions.steps, forPackages: packages, evidence: evidence).map(\.id)
        }

        // One decision: a manual fix, and a finding by its Homebrew target.
        #expect(ids("npm:react") == ["manual:react@2.0.0"])
        #expect(ids("brew:ripgrep") == ["finding:d-brew"])

        // Several decisions keep the order of Needs You.
        #expect(Set(ids("npm:zod")) == ["manual:zod@2.0.0", "manual:zod@3.0.0"])
        #expect(ids("npm:react", "npm:zod").count == 3)
        #expect(ids("npm:react", "npm:hiddenpkg") == ["manual:react@2.0.0"])

        // None: the update is snoozed, or the name is from another ecosystem.
        #expect(ids("npm:hiddenpkg").isEmpty)
        #expect(ids("pypi:react").isEmpty)

        // The evidence names the package of a finding in a repository.
        let finding = SecurityFindingItem(target: "own/alpha", package: "lodash", version: "4.17.20",
                                          vuln: "CVE-2026-9999", severity: "high", fixedIn: "4.17.21",
                                          epss: "", url: "", source: "grype", kev: false, malicious: false, priority: "high")
        let evidence = SecurityEvidence(targets: [], digest: digest, verdicts: [:], findings: [finding], secrets: [], supplyChain: [])
        #expect(ids("npm:lodash", evidence: evidence) == ["finding:d-app"])

        // The buttons in both views, for the images.
        let row = { (name: String) in
            StarList.Package(id: "npm:\(name)", name: name, kind: "npm", description: "Invented package", repository: "a/\(name)",
                             uses: [.init(by: "own/alpha", version: "1.0.0")], technology: "", verdict: "", findings: .init(urgent: 1))
        }
        let list = try #require(StarList.decode(Self.list([
            Self.repository("a/react", uses: Self.use, pushed: "2022-01-01T00:00:00Z"), Self.repository("a/zod", uses: Self.use),
        ])))
        let map = StarMap(list.repositories, packages: ["react", "zod", "hiddenpkg"].map(row))
        try await SecurityViewSnapshotTests.draw([
            ("stack-packages-decisions", .stack, .init(security: scan, projects: overview, stackMode: .packages, starMap: map)),
            ("stack-inspector-decision", .stack, .init(security: scan, projects: overview, inspected: .repository("a/react"), stackMode: .map, starMap: map)),
        ])
    }

    // MARK: - View

    @Test func zoomKeepsThePlaceUnderThePointer() {
        var viewport = StarMapViewport(bounds: CGRect(x: -10, y: -10, width: 20, height: 20), size: CGSize(width: 800, height: 600))
        let place = CGPoint(x: 3, y: -2), anchor = viewport.point(place)
        viewport.zoom(to: 3, around: anchor)
        #expect(distance(viewport.point(place), anchor) < 0.001)
        viewport.zoom(to: 100, around: anchor)
        #expect(viewport.zoom == StarMapViewport.zoomRange.upperBound)
        viewport.zoom(to: 0.1, around: anchor)
        #expect(viewport.zoom == 1 && viewport.pan == .zero, "the whole map, in the middle")
    }

    @Test func aFarRepositoryMovesIntoView() {
        var viewport = StarMapViewport(bounds: CGRect(x: -10, y: -10, width: 20, height: 20), size: CGSize(width: 800, height: 600))
        for corner in [CGPoint(x: -10, y: -10), CGPoint(x: 10, y: 10)] {
            #expect(CGRect(origin: .zero, size: viewport.size).contains(viewport.point(corner)), "zoom 1 shows everything")
        }
        viewport.zoom(to: 8, around: CGPoint(x: 400, y: 300))
        viewport.reveal(CGPoint(x: 9, y: 9))
        #expect(distance(viewport.point(CGPoint(x: 9, y: 9)), CGPoint(x: 400, y: 300)) < 1)
    }

    @Test func arrowKeysStayInTheirDirection() {
        let places = [CGPoint(x: 0, y: 0), CGPoint(x: 5, y: 1), CGPoint(x: 9, y: 0), CGPoint(x: 0, y: 5), CGPoint(x: -1, y: -6)]
        func next(_ direction: MoveCommandDirection, among shown: Set<Int> = [0, 1, 2, 3, 4]) -> Int? {
            StarMapView.next(from: 0, direction, places: places, among: shown)
        }
        #expect(next(.right) == 1 && next(.down) == 3 && next(.up) == 4 && next(.left) == nil)
        #expect(next(.right, among: [0, 2]) == 2, "a hidden repository is skipped")
    }
}

/// The map in a window, without the app.
@MainActor struct StarMapLayoutTests {
    @Test func theMapNeedsNoMoreRoomThanTheWindow() throws {
        let map = try StarMapTests.map((0..<300).map { StarMapTests.repository("clay/bowl\($0)", "Bowl number\($0 % 9)", topics: ["pottery"]) })
        var drawn: CGSize = .zero
        let view = StarMapView(map: map, shown: Set(map.repositories.indices), selected: nil) { _ in }
            .onGeometryChange(for: CGSize.self, of: \.size) { drawn = $0 }
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height < 400, "\(host.fittingSize)")
        #expect(drawn == CGSize(width: 700, height: 500))
        #expect(window.contentLayoutRect.height == 500)
        window.close()
    }

    @Test static func drawsTheMapInBothAppearances() async throws {
        let map = try StarMapTests.map(StarMapTests.mixed, packages: StarMapTests.samplePackages, technologies: StarMapTests.sampleTechnologies)
        try await SecurityViewSnapshotTests.draw([
            ("stack-map", .stack, .init(stackMode: .map, starMap: map)),
            ("stack-map-filter", .stack, .init(stackMode: .map, starMap: map, starFilter: .used)),
            ("stack-map-inspector", .stack, .init(inspected: .repository("clay/bowl0"), stackMode: .map, starMap: map)),
            ("stack-curated", .stack, .init(stackMode: .curated, starMap: map)),
            ("stack-packages", .stack, .init(stackMode: .packages, starMap: map)),
            ("stack-map-empty", .stack, .init(stackMode: .map)),
        ])
    }

    /// Renders a snapshot from a public stars file supplied via `SJEL_PUBLIC_STARS_FILE`.
    @Test static func drawsPublicStarsSnapshotIfConfigured() async throws {
        guard let path = ProcessInfo.processInfo.environment["SJEL_PUBLIC_STARS_FILE"],
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let decoded = StarList.decode(data) else { return }
        let projects = ["own/alpha", "own/beta", "clients/gamma", "own/delta", "own/epsilon"]
        let repos = decoded.repositories.enumerated().map { index, repo in
            guard index < 60 else { return repo }
            let primary = projects[index % projects.count]
            let secondary = index % 3 == 0 ? projects[(index + 1) % projects.count] : nil
            let uses = [primary, secondary].compactMap { $0 }.map { StarList.Use(by: $0, package: "pkg:\(repo.shortName)") }
            return StarList.Repository(name: repo.name, description: repo.description, language: repo.language,
                                       topics: repo.topics, license: repo.license, stars: repo.stars, pushed: repo.pushed,
                                       archived: repo.archived, private: repo.private, starredAt: repo.starredAt, own: repo.own,
                                       fork: repo.fork, contributed: repo.contributed, uses: uses, technology: repo.technology,
                                       verdict: index < 12 ? "adopt" : repo.verdict, radar: repo.radar)
        }
        let pkgs = projects.map { project in
            StarList.Package(id: "npm:\(project)", name: project, kind: "npm", description: "", repository: "",
                             uses: [.init(by: project, version: "1.0.0")], technology: "", verdict: "", findings: nil)
        }
        let map = StarMap(repos, packages: pkgs)
        print("PUBLIC STARS: repos=\(repos.count) groups=\(map.groups.count) inGroup=\(map.groups.reduce(0) { $0 + $1.members.count }) largest=\(map.groups.first?.members.count ?? 0) links=\(map.links.count)")
        for group in map.groups.prefix(10) {
            let names = group.members.prefix(6).map { repos[$0].shortName }.joined(separator: ", ")
            print("  [\(group.members.count)] \(group.title): \(names)")
        }
        try await SecurityViewSnapshotTests.draw([
            ("stack-public-map", .stack, .init(stackMode: .map, starMap: map)),
            ("stack-public-map-selected", .stack, .init(inspected: .repository(repos[0].name), stackMode: .map, starMap: map)),
        ])
    }
}
