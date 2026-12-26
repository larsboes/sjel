import Foundation
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// The technology list, its search and its graph. All names are invented, except in the search test.
struct StackViewTests {
    static func technology(_ name: String, area: String = "Tools", use: String = "shape clay", verdict: String = "", proposed: Bool = false,
                           insteadOf: [String] = [], connectsTo: [(String, Bool)] = [], packages: [String] = [], installed: String = "",
                           projects: String = "", findings: String = "") -> String {
        let alternatives = insteadOf.map { #"{"name": "\#($0)", "inferred": false}"# }.joined(separator: ",")
        let connections = connectsTo.map { #"{"name": "\#($0.0)", "inferred": \#($0.1)}"# }.joined(separator: ",")
        let ids = packages.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        {"name": "\(name)", "note": "Knowledge/Technologies/\(name)", "has_note": \(!verdict.isEmpty), "area": "\(area)", "use": "\(use)",
         "because": "It is quick and needs no setup.", "where": "\(verdict.isEmpty ? "In use: alpha" : "")", "verdict": "\(verdict)", "proposed": \(proposed),
         "instead_of": [\(alternatives)], "connects_to": [\(connections)], "packages": [\(ids)], "links": ["https://example.com/docs", "http://example.com"],
         "installed": "\(installed)", "projects": [\(projects)], "findings": [\(findings)]}
        """
    }

    static func stack(_ technologies: [String], version: Int = 1, noNote: String = "", problems: String = "") -> Data {
        Data("""
        {"schema_version": \(version), "generated": "2026-12-20T09:00:00", "scanned": "", "technologies": [\(technologies.joined(separator: ","))],
         "no_note": [\(noNote)], "problems": [\(problems)]}
        """.utf8)
    }

    static let alpha = """
    {"name": "own/alpha", "findings": 3, "uses": [
      {"id": "npm:@potter/kit", "folder": "", "spec": "^5", "versions": ["5.0.0"]},
      {"id": "npm:potter", "folder": "", "spec": "^1.0", "versions": ["1.2.0"]},
      {"id": "npm:potter", "folder": "web", "spec": "^1.0", "versions": ["1.2.0"]},
      {"id": "npm:potter", "folder": "tools", "spec": "0.9", "versions": []}]}
    """
    static let finding = #"{"target": "own/alpha", "project": "own/alpha", "package": "potter", "version": "1.2.0", "severity": "high", "vuln": "CVE-1", "fixed_in": "1.2.1", "url": "", "urgent": true}"#

    /// The file of `test_stack.py` and this one have the same fields.
    @Test func decodesTheFileOfTheTool() throws {
        let data = Self.stack([Self.technology("Potter", verdict: "adopt", proposed: true, insteadOf: ["hands"], connectsTo: [("Kiln", true)],
                                               packages: ["npm:potter"], installed: "9.0", projects: Self.alpha, findings: Self.finding)],
                              noNote: #"{"package": "npm:shared", "projects": ["own/a"]}"#, problems: #"{"note": "Bare", "message": "has no table"}"#)
        let stack = try #require(TechnologyStack.decode(data))
        let potter = try #require(stack.technology("Potter"))
        #expect(potter.proposed && potter.hasNote && potter.hasUrgentFinding)
        #expect(potter.connectsTo == [.init(name: "Kiln", inferred: true)])
        #expect(potter.findings.first?.fixedIn == "1.2.1")
        #expect(stack.noNote.map(\.package) == ["npm:shared"] && stack.problems.map(\.note) == ["Bare"])
        let project = try #require(potter.projects.first)
        #expect(project.versions(of: potter.packages) == "1.2.0, 0.9", "the main package, not @potter/kit")
        #expect(project.lines == ["@potter/kit 5.0.0", "potter 1.2.0 in web", "potter 0.9 in tools"])
    }

    @Test func refusesAnUnknownOrBrokenFile() throws {
        #expect(TechnologyStack.decode(Self.stack([], version: 2)) == nil)
        #expect(TechnologyStack.decode(Data("{".utf8)) == nil)
        let folder = FileManager.default.temporaryDirectory.appending(path: "stack-\(UUID())")
        #expect(AppInventoryScanner.loadStack(file: folder.appending(path: "stack.json")) == nil)
    }

    @Test func searchFindsByUseAndAlternative() throws {
        let stack = try #require(TechnologyStack.decode(Self.stack([
            Self.technology("ripgrep", use: "search text in a folder tree", insteadOf: ["grep"]),
            Self.technology("fd", use: "find files by name", insteadOf: ["find"]),
            Self.technology("Kiln", area: "Heat", use: "fire clay"),
        ])))
        func found(_ search: String) -> [String] { stack.areas(matching: search).flatMap(\.technologies).map(\.name) }
        #expect(found("search text") == ["ripgrep"])
        #expect(found("Text SEARCH ") == ["ripgrep"])
        #expect(found("grep") == ["ripgrep"])
        #expect(found("find") == ["fd"])
        #expect(found("text clay").isEmpty)
        #expect(stack.areas(matching: "").map(\.name) == ["Tools", "Heat"])
    }

    /// A note names a connection once. The graph shows it from both sides.
    @Test func aConnectionCountsInBothDirections() throws {
        let stack = try #require(TechnologyStack.decode(Self.stack([
            Self.technology("Potter", connectsTo: [("Kiln", false)]), Self.technology("Kiln", connectsTo: [("Potter", false)]),
            Self.technology("Glaze", connectsTo: [("Kiln", true)]),
        ])))
        #expect(stack.neighbors(of: try #require(stack.technology("Kiln"))) == [.init(name: "Potter", inferred: false), .init(name: "Glaze", inferred: true)])
        #expect(stack.neighbors(of: try #require(stack.technology("Glaze"))).map(\.name) == ["Kiln"])
    }

    @MainActor @Test func aRouteKnowsWhetherItsTechnologyIsListed() throws {
        let stack = TechnologyStack.decode(Self.stack([Self.technology("Kiln", use: "fire clay")]))
        func visibility(_ name: String, search: String = "", stack: TechnologyStack?) -> RouteRow.Visibility {
            AppInventoryView(tab: .stack, fixture: .init(search: search, stack: stack)).visibility(of: .technology(name))
        }
        #expect(visibility("Kiln", stack: stack) == .shown)
        #expect(visibility("Kiln", search: "fire", stack: stack) == .shown)
        #expect(visibility("Kiln", search: "wheel", stack: stack) == .hidden)
        #expect(visibility("gone", stack: stack) == .unknown)
        #expect(visibility("Kiln", stack: nil) == .unknown)
    }

    // MARK: - Graph

    @Test(arguments: [CGFloat(900), 560, 300], [(0, 0), (1, 0), (0, 3), (4, 11), (9, 1)])
    func nothingOverlapsInTheGraph(width: CGFloat, counts: (Int, Int)) {
        let layout = StackGraphLayout(neighbors: counts.0, projects: counts.1, width: width)
        #expect(layout == StackGraphLayout(neighbors: counts.0, projects: counts.1, width: width), "the places are stable")
        #expect(layout.nodes.count == 1 + counts.0 + counts.1 && layout.edges.count == counts.0 + counts.1)
        let bounds = CGRect(origin: .zero, size: layout.size).insetBy(dx: -0.5, dy: -0.5)
        let boxes = layout.nodes.compactMap { layout.frames[$0] } + [layout.neighborHeading, layout.projectHeading].compactMap { $0 }
        for (index, box) in boxes.enumerated() {
            #expect(bounds.contains(box), "\(box) is outside \(bounds)")
            #expect(box.width >= 100, "a name needs room")
            for other in boxes[(index + 1)...] { #expect(!box.intersects(other), "\(box) and \(other)") }
        }
        // A line touches only its own node.
        for edge in layout.edges {
            for step in 1..<20 {
                let point = Self.point(edge, at: CGFloat(step) / 20)
                for node in layout.nodes where node != edge.node && node != .center {
                    #expect(layout.frames[node]?.contains(point) == false, "the line to \(edge.node) crosses \(node)")
                }
            }
        }
    }

    private static func point(_ edge: StackGraphLayout.Edge, at t: CGFloat) -> CGPoint {
        let u = 1 - t, weights = [u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t]
        let points = [edge.start, edge.control1, edge.control2, edge.end]
        return CGPoint(x: zip(weights, points).reduce(0) { $0 + $1.0 * $1.1.x }, y: zip(weights, points).reduce(0) { $0 + $1.0 * $1.1.y })
    }

    @Test func arrowKeysReachEveryNode() {
        let wide = StackGraphLayout(neighbors: 3, projects: 5, width: 900)
        #expect(wide.node(from: .center, .left) == .neighbor(1))
        #expect(wide.node(from: .center, .right) == .project(2))
        #expect(wide.node(from: .neighbor(1), .right) == .center, "the middle comes before the far column")
        #expect(wide.node(from: .neighbor(0), .down) == .neighbor(1))
        #expect(wide.node(from: .neighbor(0), .up) == nil)
        for (width, start) in [(CGFloat(900), StackGraphLayout.Node.center), (300, .center)] {
            let layout = StackGraphLayout(neighbors: 3, projects: 5, width: width)
            var reached: Set = [start], open = [start]
            while let node = open.popLast() {
                for direction in [StackGraphLayout.Direction.up, .down, .left, .right] {
                    if let next = layout.node(from: node, direction), reached.insert(next).inserted { open.append(next) }
                }
            }
            #expect(reached == Set(layout.nodes), "width \(width)")
        }
    }
}

/// Draws the Stack tab with invented data. Set `TEST_RUNNER_SJEL_SNAPSHOT_DIR` to keep the images.
@MainActor struct StackViewSnapshotTests {
    private static let areas: [(String, [String])] = [
        ("Languages and type checking", ["Potter", "Slip", "Terracotta"]), ("Runtimes and package managers", ["Kiln", "Wheel and bat"]),
        ("Linters, formatters and checks", ["Glaze", "Sieve", "Calipers", "Sponge", "Trimmer", "Level", "Loupe"]),
        ("Command-line tools", ["Awl", "Rib", "Wire", "Needle", "Loop", "Knife"]), ("User interfaces", ["Mosaic", "Tile and grout", "Fresco"]),
        ("Data and streaming", ["Conveyor", "Pantry"]), ("Machine learning, documents and media", ["Stencil", "A very long technology name"]),
        ("Infrastructure", ["Workshop", "Shed"]), ("Apple development", ["Workbench"]),
    ]

    private static func stack() throws -> TechnologyStack {
        var rows: [String] = []
        for (area, names) in areas {
            for (index, name) in names.enumerated() {
                let verdict = ["adopt", "", "assess", "hold", "trial"][index % 5]
                rows.append(name == "Potter" ? potter(area)
                    : StackViewTests.technology(name, area: area, use: "do the work of \(name.lowercased()) quickly", verdict: verdict, proposed: index % 2 == 0 && !verdict.isEmpty,
                                                connectsTo: name == "Glaze" ? [("Potter", true)] : [], packages: ["npm:x"], installed: index == 1 ? "2.1.0" : ""))
            }
        }
        return try #require(TechnologyStack.decode(StackViewTests.stack(
            rows, noNote: #"{"package": "npm:shared-package", "projects": ["own/alpha", "own/beta", "clients/gamma"]}"#,
            problems: #"{"note": "Glaze", "message": "has no row `Instead of`"}"#)))
    }

    private static func potter(_ area: String) -> String {
        let more = ["own/beta/plugins/a-long-plugin-name", "clients/gamma", "forks/delta", "own/epsilon", "own/zeta"].map {
            #"{"name": "\#($0)", "findings": 0, "uses": [{"id": "npm:potter", "folder": "", "spec": "", "versions": ["1.3.0"]}]}"#
        }
        return StackViewTests.technology("Potter", area: area, use: "shape clay on a turning wheel", verdict: "adopt", proposed: true, insteadOf: ["hands", "Slip"],
                                         connectsTo: [("Kiln", false), ("Mosaic", false), ("Conveyor", false)], packages: ["npm:potter", "npm:@potter/kit"],
                                         projects: ([StackViewTests.alpha] + more).joined(separator: ","), findings: StackViewTests.finding)
    }

    @Test static func drawsTheListAndTheGraphInBothAppearances() async throws {
        let stack = try stack()
        try await SecurityViewSnapshotTests.draw([
            ("stack-list", .stack, .init(stack: stack)),
            ("stack-inspector", .stack, .init(stack: stack)),
            ("stack-search", .stack, .init(search: "clay wheel", stack: stack)),
            ("stack-graph", .stack, .init(stack: stack, stackMode: .graph)),
            ("stack-graph-none", .stack, .init(stack: stack, stackMode: .graph)),
            ("stack-empty", .stack, .init()),
        ], routes: ["stack-inspector": .technology("Potter"), "stack-graph": .technology("Potter")])
    }
}
