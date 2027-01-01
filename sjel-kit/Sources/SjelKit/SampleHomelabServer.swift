#if DEBUG
import Foundation

/// A stand-in for the web app's projects, tools and map in app tests, with invented content.
public final class SampleHomelabServer: Sendable {
    private let isDown: Bool
    public static let address = URL(string: "https://sjel.example")!

    public init(isDown: Bool = false) { self.isDown = isDown }

    @Sendable public func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard !isDown, let url = request.url else { throw URLError(.notConnectedToInternet) }
        func answer(_ data: Data, _ status: Int = 200) -> (Data, URLResponse) {
            (data, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        switch url.path() {
        case "/api/projects": return answer(Self.projects())
        case "/api/tools": return answer(Self.tools())
        case "/api/map": return answer(Self.map())
        case "/api/screens/map":
            // The page of this checkout, when a test names it. Without it the app shows the native map.
            guard let file = ProcessInfo.processInfo.environment["SJEL_MAP_SCREEN"], let page = try? Data(contentsOf: URL(filePath: file)) else { return answer(Data(), 404) }
            return answer(page)
        case "/api/calendar/hours": return answer(Self.hours())
        case "/api/decisions/answers": return answer(Data(#"{"answer":null}"#.utf8))
        default: return answer(Data(), 404)
        }
    }

    /// Work from 9 to 17 and free time in the evening, on each day.
    public static func hours(now: Date = .now) -> Data {
        data([
            "schema": 1, "saved_at": (now.timeIntervalSince1970 * 1000).rounded(),
            "days": (0..<28).map { ["date": PlanDate.text(day: Calendar.current.date(byAdding: .day, value: $0, to: now)!), "work": [[540, 1020]], "free": [[1080, 1320]]] as [String: Any] }
        ])
    }

    public static func projects(now: Date = .now) -> Data {
        let now = (now.timeIntervalSince1970 * 1000).rounded()
        func task(_ title: String, due: String? = nil, doing: Bool = false) -> [String: Any] {
            ["title": title, "url": "obsidian://open?vault=Sample&file=\(title.filter(\.isLetter))", "due": due ?? NSNull(), "doing": doing]
        }
        func update(_ package: String, _ current: String, _ latest: String, needsYou: Bool) -> [String: Any] {
            ["package": package, "current": current, "latest": latest, "severity": needsYou ? "high" : "", "vuln": "", "route": needsYou ? "Needs you" : "Updates itself",
             "reason": needsYou ? "A new major version" : "", "needs_you": needsYou]
        }
        func project(_ name: String, tasks: [[String: Any]] = [], updates: [[String: Any]] = [], findings: [[String: Any]] = []) -> [String: Any] {
            ["name": name, "group": name.split(separator: "/").first.map(String.init) ?? "", "technologies": 3, "packages": 12, "policy": "manual",
             "updates": updates, "findings": ["count": findings.count, "items": findings], "tasks": tasks]
        }
        let finding: [String: Any] = ["place": "own/choir-site", "package": "sample-images", "version": "0.3.1", "severity": "high", "vuln": "GHSA-sample", "fixed_in": ["0.3.4"],
                                      "url": "https://example.com/GHSA-sample", "urgent": true]
        let fix: [String: Any] = ["package": "sample-maps", "current": "5.9.0", "latest": "6.0.0", "severity": "high", "reason": "A new major version", "projects": ["own/harbour-map"]]
        return data([
            "schema": 1, "saved_at": now,
            "sources": [["name": "stack", "label": "Technologies and projects", "state": "ok", "at": now], ["name": "tasks", "label": "Project tasks", "state": "ok", "at": now]],
            "security": ["headline": "1 decision", "gap": "", "urgent": true, "automatic": 4, "reported": 0,
                         "decisions": [["id": "a", "target": "own/choir-site", "title": "Update sample-images to 0.3.4", "why": "A picture can read memory that is not its own.",
                                        "command": "bun update sample-images", "urgent": true]],
                         "fixes": [fix], "waiting": []] as [String: Any],
            "other_findings": [],
            "projects": [
                project("own/harbour-map", tasks: [task("Choose the tile style", doing: true), task("Draw the ferry lines"), task("Check the depth labels")],
                        updates: [update("sample-maps", "5.9.0", "6.0.0", needsYou: true), update("sample-tiles", "4.3.0", "4.4.0", needsYou: false)]),
                project("own/choir-site", tasks: [task("Add the summer concert", due: "2030-05-14")], findings: [finding]),
                project("own/seed-catalogue"), project("clients/tide-clock", tasks: [task("Order the case")]),
            ],
        ])
    }

    /// Name, area, purpose, verdict, what it replaces, and the projects.
    private static let technologies: [(name: String, area: String, use: String, verdict: String, instead: String?, projects: [String])] = [
        ("Svelte", "Web", "Web pages", "adopt", "React", ["own/harbour-map", "own/seed-catalogue"]),
        ("Astro", "Web", "Sites with much text", "adopt", nil, ["own/choir-site"]),
        ("TypeScript", "Web", "Code for the browser", "adopt", nil, ["own/harbour-map", "own/choir-site", "own/seed-catalogue"]),
        ("sample-images", "Web", "Shrinks photos", "trial", nil, ["own/choir-site", "own/seed-catalogue"]),
        ("SQLite", "Data", "Keeps records in one file", "adopt", nil, ["own/harbour-map", "own/seed-catalogue"]),
        ("MapLibre", "Data", "Draws maps", "adopt", nil, ["own/harbour-map", "clients/tide-clock"]),
        ("DuckDB", "Data", "Questions to big tables", "assess", nil, ["own/harbour-map"]),
        ("React", "Web", "Web pages", "hold", nil, []),
    ]
    private static let packages = ["sample-tiles", "sample-routes", "sample-colours", "sample-fonts", "sample-dates"]

    private static var repositories: [[String: Any]] {
        func one(_ name: String, _ description: String, _ language: String, stars: Int, own: Bool = false, usedBy: [String] = []) -> [String: Any] {
            ["name": name, "description": description, "language": language, "stars": stars, "archived": false, "private": own && stars == 0, "verdict": "", "radar": "",
             "technology": "", "topics": [String](), "used_by": usedBy, "starred": !own, "own": own, "forked": false, "contributed": false]
        }
        return [
            one("sample/tiles", "Cuts maps into tiles", "Rust", stars: 5200, usedBy: ["own/harbour-map"]), one("sample/harbour-map", "Ferries on a map", "TypeScript", stars: 14, own: true),
            one("sample/choir-site", "A site for a choir", "Astro", stars: 3, own: true), one("sample/colours", "Finds readable colours", "Swift", stars: 870),
        ]
    }

    public static func tools(now: Date = .now) -> Data {
        data([
            "schema": 1, "saved_at": (now.timeIntervalSince1970 * 1000).rounded(), "sources": [[String: Any]](), "packages": NSNull(), "repositories": repositories,
            "technologies": technologies.map { one -> [String: Any] in
                ["name": one.name, "note": "Technologies/\(one.name)", "area": one.area, "use": one.use, "because": "It is small and does one job.", "where": "", "verdict": one.verdict,
                 "proposed": one.verdict == "trial", "installed": "", "packages": [String](), "links": [String](), "connects_to": [String](), "findings": [String](),
                 "projects": one.projects.map { ["name": $0, "uses": ["\(one.name.lowercased()) ^1.0.0"]] },
                 "instead_of": one.instead.map { [["name": $0, "inferred": false, "known": true] as [String: Any]] } ?? []]
            },
        ])
    }

    public static func map(now: Date = .now) -> Data {
        let projects = ["own/harbour-map", "own/choir-site", "own/seed-catalogue", "clients/tide-clock"]
        func node(_ kind: String, _ name: String, _ detail: String, _ group: String, findings: Int = 0) -> [String: Any] {
            ["id": "\(kind):\(name)", "kind": kind, "label": name, "detail": detail, "group": group, "findings": findings, "urgent": findings > 0]
        }
        let nodes = projects.map { node("project", $0, "", "own") }
            + technologies.map { node("technology", $0.name, $0.use, $0.area, findings: $0.name == "sample-images" ? 1 : 0) } + packages.map { node("package", $0, "npm", "npm") }
        func place(_ name: String) -> Int { nodes.firstIndex { $0["label"] as? String == name } ?? 0 }
        let uses = technologies.flatMap { one in one.projects.map { ["from": place($0), "to": place(one.name), "relation": "uses", "version": "^1.0.0"] as [String: Any] } }
            + packages.map { ["from": place("own/harbour-map"), "to": place($0), "relation": "uses", "version": "2.1.0"] }
        let instead = technologies.compactMap { one in one.instead.map { ["from": place(one.name), "to": place($0), "relation": "instead"] as [String: Any] } }
        return data(["schema": 1, "saved_at": (now.timeIntervalSince1970 * 1000).rounded(), "sources": [[String: Any]](), "nodes": nodes, "links": uses + instead])
    }

    private static func data(_ value: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }
}
#endif
