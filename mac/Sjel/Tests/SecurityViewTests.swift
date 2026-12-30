import AppKit
import Foundation
import ScreenCaptureKit
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// What the Security and Projects tabs load and list. All data is invented and lives in a temporary folder.
struct SecurityViewTests {
    /// A scan folder with two repositories, an app and their findings.
    static func scanFolder(digest: String? = nil) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "security-view-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var files = [
            "targets.csv": """
            name,kind,path,visibility,gatekeeper,components,critical,high,medium,low,unknown,secrets,error
            own/alpha,repo,/sample/alpha,private,,24,1,1,0,0,0,0,
            own/beta,repo,/sample/beta,private,,24,0,0,0,0,0,0,
            Sample.app,app,/sample/Sample.app,,notarized-developer-id,40,0,2,0,0,0,-1,
            """,
            "findings.csv": """
            target,package,version,location,extra_locations,vuln,aliases,severity,fixed_in,epss,url,source,kev,malicious,priority
            own/alpha,plain,1.0,bun.lock,,CVE-2026-1,,high,,,,grype,false,false,review
            own/alpha,fixed,1.0,bun.lock,"[""web/bun.lock"", ""tools/bun.lock""]",CVE-2026-2,GHSA-aaaa GHSA-bbbb,high,1.1,,,grype,false,false,urgent
            own/alpha,exploited,1.0,bun.lock,,CVE-2026-3,,critical,,,,grype,true,false,urgent
            Sample.app,bundled,2.0,,,CVE-2026-4,,high,2.1,,,grype,false,false,urgent
            """,
            "scan.json": #"{"scanned": "2026-12-20T09:00:00", "generation": "g", "errors": []}"#,
        ]
        files[SecurityDigestSummary.fileName] = digest
        for (name, text) in files { try Data(text.utf8).write(to: folder.appending(path: name)) }
        return folder
    }

    @Test func groupsTheFindingsOncePerLoad() throws {
        let folder = try Self.scanFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(AppInventoryScanner.loadSecurityScan(folder: folder, includeEvidence: false)?.evidence == nil)
        let evidence = try #require(AppInventoryScanner.loadSecurityScan(folder: folder)?.evidence)
        let alpha = try #require(evidence.byTarget["own/alpha"])
        #expect(alpha.findings.map(\.package) == ["exploited", "fixed", "plain"])
        #expect(alpha.fixable == 1)
        #expect(alpha.findings[1].locations == ["bun.lock", "web/bun.lock", "tools/bun.lock"])
        #expect(alpha.findings[1].aliases == "GHSA-aaaa GHSA-bbbb")
        #expect(evidence.byTarget["Sample.app"]?.findings.first?.locations == [])
        #expect(evidence.byTarget["own/beta"] == nil)
        #expect(evidence.reviewedTargets.map(\.name) == ["own/beta"])
    }

    /// `own/alpha` and `Sample.app` have critical and high findings with a fix. Only the digest says what needs action.
    @Test func onlyTheDigestSaysWhatNeedsAction() throws {
        let clear = try Self.scanFolder(digest: Self.digest(items: []))
        let open = try Self.scanFolder(digest: Self.digest(items: ["own/alpha", "mac-posture"]))
        defer { for folder in [clear, open] { try? FileManager.default.removeItem(at: folder) } }
        let calm = try #require(AppInventoryScanner.loadSecurityScan(folder: clear))
        #expect(calm.digest?.items.isEmpty == true)
        #expect(calm.evidence?.otherTargets.map(\.name) == ["own/alpha", "Sample.app"])

        let busy = try #require(AppInventoryScanner.loadSecurityScan(folder: open))
        #expect(busy.digest?.items.map(\.target) == ["own/alpha", "mac-posture"])
        // A target that needs action is not listed a second time.
        #expect(busy.evidence?.otherTargets.map(\.name) == ["Sample.app"])
        #expect(busy.evidence?.reviewedTargets.map(\.name) == ["own/beta"])
    }

    /// `build_digest` decides the reasons. A file from before it wrote them has no `left_out`.
    @Test func showsWhyATargetNeedsNoAction() throws {
        let reasons = ["own/alpha": "Its matches have no fix yet.", "own/a_b": "The repository is archived.", "own/beta": "An older reason."]
        let digest = Self.digest(items: [], leftOut: reasons)
        #expect(SecurityDigestSummary.decode(Data(digest.utf8))?.leftOutReasons == reasons)
        let old = digest.replacing(#/"left_out": \[.*?\], /#, with: "")
        #expect(!old.contains("left_out"))
        #expect(SecurityDigestSummary.decode(Data(old.utf8))?.leftOutReasons == [:])

        let folder = try Self.scanFolder(digest: digest)
        defer { try? FileManager.default.removeItem(at: folder) }
        var scan = try #require(AppInventoryScanner.loadSecurityScan(folder: folder))
        let alpha = try #require(scan.targets(named: "own/alpha").first), beta = try #require(scan.targets(named: "own/beta").first)
        #expect(scan.leftOutReason(alpha) == "Its matches have no fix yet.")
        #expect(scan.leftOutReason(try #require(scan.targets(named: "Sample.app").first)) == nil)
        scan.verdicts["own/beta"] = SecurityVerdict(target: "own/beta", verdict: "ok", notes: "")
        #expect(scan.leftOutReason(beta) == nil, "the saved verdict is newer than the digest")
    }

    /// `autopilot.py ack` without a key marks every event, so an event without a key or a time has no action of its own.
    @Test func markingOneEventNamesItsKeyAndTime() throws {
        let json = #"{"events": [{"key": "watch:a", "time": "2026-12-20T09:31:00"}, {"key": "watch:a", "time": "2026-12-21T09:31:00"}, {"key": "", "time": "2026-12-20T09:31:00"}, {"title": "No key"}]}"#
        let events = try #require(AppInventoryScanner.parseAutopilotJSON(Data(json.utf8))).events
        #expect(events[0].seenArguments == ["ack", "--key", "watch:a", "--time", "2026-12-20T09:31:00"])
        #expect(events[2].seenArguments == nil && events[3].seenArguments == nil)
        #expect(Set(events.map(\.id)).count == 4)
        #expect(AutopilotStatus.allSeenArguments == ["ack"])
    }

    /// `remediate.py` updates everything when the package list is empty.
    @Test func anEmptySelectionNeverMeansAll() throws {
        let overview = try #require(AppInventoryScanner.parseProjectsOverviewJSON(Data(#"{"projects": [{"name": "own/alpha", "path": "/sample/alpha", "updates": [{"package": "free"}, {"package": "later", "snoozed": true}, {"package": "manual", "auto_updatable": false}]}]}"#.utf8)))
        let project = overview.projects[0]
        #expect(project.chosenUpdates([]) == nil)
        #expect(project.chosenUpdates(["free", "later"])?.map(\.package) == ["free"])
        #expect(project.chosenUpdates(["later", "manual", "gone"]) == [])
        #expect(throws: RemediationError.self) { try SecurityRemediationRunner.projectUpdateArgs(path: "/sample/alpha", packages: []) }
        #expect(throws: RemediationError.self) { try SecurityRemediationRunner.projectUpdateArgs(path: "/sample/alpha", packages: [" ", ""]) }
        #expect(try SecurityRemediationRunner.projectUpdateArgs(path: "/sample/alpha", packages: ["free", "plain"])
            == ["project-update", "--path", "/sample/alpha", "--packages", "free,plain"])
    }

    @Test func aSavedVerdictNamesItsTargetToTheDigest() {
        #expect(SecurityRemediationRunner.digestArgs(folder: URL(filePath: "/sample/Security"), renewed: "own/alpha")
            == ["digest", "--security-dir", "/sample/Security", "--write", "--renewed", "own/alpha"])
    }

    @Test func aRepeatedIdentifierSelectsNoItem() throws {
        let folder = try Self.scanFolder(digest: Self.digest(items: ["own/alpha", "own/alpha", "own/beta"]))
        defer { try? FileManager.default.removeItem(at: folder) }
        let scan = try #require(AppInventoryScanner.loadSecurityScan(folder: folder))
        #expect(scan.digest?.item(id: "id-own/alpha") == nil)
        #expect(scan.digest?.item(id: "id-own/beta")?.target == "own/beta")
        #expect(scan.reportIssue == "The decision identifiers are incomplete.")
    }

    @Test func anOlderLoadNeverReplacesNewerData() {
        var loads = LoadOrder()
        let first = loads.begin(), second = loads.begin()
        #expect([second, first].map { loads.accept($0) } == [true, false])
        // The third may show its data until the fourth has its own.
        let third = loads.begin(), fourth = loads.begin()
        #expect([third, fourth, third].map { loads.accept($0) } == [true, true, false])
    }

    /// `scan.py` writes secrets of shell files as `dotfiles` and agent settings as `agent-configs`. `targets.csv` has neither.
    @Test func evidenceWithoutATargetIsListed() throws {
        let folder = try Self.scanFolder(digest: Self.digest(items: []))
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("repo,visibility,rule,file,line,commit,date\ndotfiles,local,sample-rule,~/.samplerc,3,working-tree,2026-12-20\n".utf8)
            .write(to: folder.appending(path: "secrets.csv"))
        try Data("target,category,severity,location,detail\nagent-configs,unpinned-runner,medium,~/.sample/mcp.json,npx without a version\n".utf8)
            .write(to: folder.appending(path: "supply_chain.csv"))
        let scan = try #require(AppInventoryScanner.loadSecurityScan(folder: folder))
        let listed = try #require(scan.evidence?.otherTargets.filter(\.isEvidenceOnly))
        #expect(Set(listed.map(\.name)) == ["dotfiles", "agent-configs"])
        #expect(listed.allSatisfy { $0.path.isEmpty && scan.targets(named: $0.name) == [$0] })
        #expect(scan.evidence?.byTarget["dotfiles"]?.secrets.count == 1)
        #expect(scan.evidence?.otherTargets.contains { $0.name == "own/alpha" && !$0.isEvidenceOnly } == true)
    }

    /// The inspector has live actions, so it closes with its row. An item that is gone stays and says so.
    @MainActor @Test func aHiddenRowClosesTheInspector() throws {
        let folder = try Self.scanFolder(digest: Self.digest(items: ["own/alpha"]))
        defer { try? FileManager.default.removeItem(at: folder) }
        let security = AppInventoryScanner.loadSecurityScan(folder: folder)
        func shown(_ item: InspectedItem, filter: AppInventoryView.SecurityFilter = .actionNeeded, search: String = "") -> Bool {
            let fixture = AppInventoryFixture(security: security, filter: filter, inspected: item, search: search)
            return AppInventoryView(tab: item.tab, fixture: fixture).shownInspected == item
        }
        #expect(shown(.finding("id-own/alpha")))
        #expect(!shown(.finding("id-own/alpha"), search: "beta"))
        #expect(!shown(.finding("id-own/alpha"), filter: .other))
        #expect(shown(.finding("gone")))
    }

    @MainActor @Test func aRouteKnowsWhetherItsRowIsListed() throws {
        let folder = try Self.scanFolder(digest: Self.digest(items: ["own/alpha"]))
        defer { try? FileManager.default.removeItem(at: folder) }
        let projects = AppInventoryScanner.parseProjectsOverviewJSON(Data(#"{"projects": [{"name": "own/alpha", "path": "/sample/alpha"}]}"#.utf8))
        func visibility(_ route: SjelRoute, evidence: Bool = true, filter: AppInventoryView.SecurityFilter = .actionNeeded, search: String = "") -> RouteRow.Visibility {
            let security = AppInventoryScanner.loadSecurityScan(folder: folder, includeEvidence: evidence)
            return AppInventoryView(tab: .security, fixture: .init(security: security, projects: projects, filter: filter, search: search)).visibility(of: route)
        }
        #expect(visibility(.securityTarget("own/alpha")) == .shown)
        #expect(visibility(.securityTarget("own/alpha"), filter: .other) == .hidden)
        #expect(visibility(.securityTarget("Sample.app"), filter: .other) == .shown)
        #expect(visibility(.securityTarget("Sample.app"), filter: .other, search: "beta") == .hidden)
        #expect(visibility(.securityTarget("own/beta"), filter: .reviewed) == .shown)
        #expect(visibility(.securityTarget("Sample.app"), evidence: false) == .unknown, "the findings still load")
        #expect(visibility(.securityTarget("gone")) == .unknown)
        #expect(visibility(.project("own/alpha"), search: "alpha") == .shown)
        #expect(visibility(.project("own/alpha"), search: "beta") == .hidden)
        #expect(visibility(.package("zod")) == .unknown)
    }

    /// `targets.csv` has no `dotfiles`, so only the digest knows its action.
    @MainActor @Test func aLinkOpensTheActiveFinding() throws {
        let folder = try Self.scanFolder(digest: Self.digest(items: ["own/alpha", "dotfiles"]))
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("repo,visibility,rule,file,line,commit,date\ndotfiles,local,sample-rule,~/.samplerc,3,working-tree,2026-12-20\n".utf8)
            .write(to: folder.appending(path: "secrets.csv"))
        let scan = try #require(AppInventoryScanner.loadSecurityScan(folder: folder))
        let items = try #require(scan.digest?.items)
        #expect(scan.linked(to: "own/alpha") == .findings([items[0]]))
        #expect(scan.linked(to: "dotfiles") == .findings([items[1]]))
        #expect(scan.linked(to: "own/beta") == .target(try #require(scan.targets.first { $0.name == "own/beta" })))
        #expect(scan.linked(to: "gone") == nil)

        // The link marks its Action Needed row and no other.
        let route = SjelRoute.securityTarget("dotfiles")
        #expect(AppInventoryView(tab: .security, fixture: .init(security: scan)).visibility(of: route) == .shown)
        #expect(items.map { AppInventoryView.isMarked($0, item: nil, route: route) } == [false, true])
        #expect(items.map { AppInventoryView.isMarked($0, item: .finding("id-own/alpha"), route: .mac(.security)) } == [true, false])
    }

    @Test func aLinkWithARepeatedIdentifierOffersNoAction() throws {
        let folder = try Self.scanFolder(digest: Self.digest(items: ["own/alpha", "own/alpha"]))
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(AppInventoryScanner.loadSecurityScan(folder: folder)?.linked(to: "own/alpha") == .ambiguous)
    }

    /// Two app folders can hold an app of the same name. The inspector then offers no action.
    @Test func aSharedNameListsBothTargets() throws {
        let folder = try Self.scanFolder(digest: Self.digest(items: []))
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "targets.csv")
        let row = "Sample.app,app,/sample/other/Sample.app,,notarized-developer-id,40,0,2,0,0,0,-1,\n"
        try Data((String(contentsOf: file, encoding: .utf8) + "\n" + row).utf8).write(to: file)
        let scan = AppInventoryScanner.loadSecurityScan(folder: folder)
        #expect(scan?.targets(named: "Sample.app").count == 2)
        #expect(scan?.linked(to: "Sample.app") == .ambiguous)
    }

    /// `security/` checks its own writer against the same file.
    @Test func anItemCarriesItsAnswersAndTheirEvidence() throws {
        let fixture = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../security/fixtures/decisions-v2.json")
        let item = try #require(SecurityDigestSummary.decode(Data(contentsOf: fixture))?.items.first)
        #expect(item.answers?.map(\.id) == ["confirm"] && item.evidence?.count == 24)
        #expect(SecurityDigestSummary.decode(Data(Self.digest(items: ["old"]).utf8))?.items.first?.answers == nil)
    }

    /// A fresh digest with one item per target.
    static func digest(items targets: [String], leftOut: [String: String] = [:]) -> String {
        let now = Int(Date.now.timeIntervalSince1970)
        let items = targets.map {
            #"{"id": "id-\#($0)", "target": "\#($0)", "kind": "vulnerabilities", "title": "Fixable vulnerabilities in \#($0)", "why": "Packages with upstream fixes: fixed.", "action_command": "", "score": 65, "hard_gate": false, "auto_fixable": \#($0 == "mac-posture")}"#
        }
        let reasons = leftOut.map { target, reason in #"{"target": "\#(target)", "reason": "\#(reason)"}"# }
        return """
        {"left_out": [\(reasons.joined(separator: ","))], "schema_version": 2, "generation": "g", "scan_errors": 0, "status": "\(targets.isEmpty ? "clean" : "attention")", "headline": "Sample",
         "actionable_count": \(targets.count), "action_items": [\(items.joined(separator: ","))],
         "scope_times": {"repos": \(now), "apps": \(now), "installed": \(now), "posture": \(now)}}
        """
    }

    /// The inventory scan takes longer than the findings, so it must not replace them when it ends.
    @Test func anInventoryScanKeepsTheFindings() throws {
        let folder = try Self.scanFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var snapshot = AppInventorySnapshot(security: AppInventoryScanner.loadSecurityScan(folder: folder))
        let findings = snapshot.security
        snapshot.adoptInventory(AppInventorySnapshot(brewAvailable: true))
        #expect(snapshot.brewAvailable)
        #expect(findings?.hasEvidence == true && snapshot.security == findings)
    }
}

/// Draws the Security and Projects tabs with invented data, in an offscreen window. Set
/// `TEST_RUNNER_SJEL_SNAPSHOT_DIR` to keep the images.
@MainActor struct SecurityViewSnapshotTests {
    @Test static func drawsTheTabsInBothAppearances() async throws {
        let folder = try SecurityViewTests.scanFolder(digest: SecurityViewTests.digest(
            items: ["own/alpha", "mac-posture"],
            leftOut: ["Sample.app": "The app has a verdict. Only a new version from its publisher can fix it.",
                      "dotfiles": "Its generic secret matches are in a repository or file that is not public."]))
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("""
        category,severity,subject,detail
        file-perms,high,~/.sample/config,readable by other users
        exposed-listener,low,"sample (pid 1, me)",listening on *:3000
        """.utf8).write(to: folder.appending(path: "posture.csv"))
        try Data("repo,visibility,rule,file,line,commit,date\ndotfiles,local,sample-rule,~/.samplerc,3,working-tree,2026-12-20\n".utf8)
            .write(to: folder.appending(path: "secrets.csv"))
        let security = AppInventoryScanner.loadSecurityScan(folder: folder)
        let projects = AppInventoryScanner.parseProjectsOverviewJSON(Data(projectsJSON.utf8))
        let repeated = try SecurityViewTests.scanFolder(digest: SecurityViewTests.digest(items: ["own/alpha", "own/alpha"]))
        defer { try? FileManager.default.removeItem(at: repeated) }
        let incomplete = AppInventoryScanner.loadSecurityScan(folder: repeated)
        let autopilot = AppInventoryScanner.parseAutopilotJSON(Data(autopilotJSON.utf8))
        let routes: [String: SjelRoute] = [
            "security-other": .securityTarget("Sample.app"), "security-link": .securityTarget("own/alpha"), "security-dotfiles": .securityTarget("dotfiles"), "projects-inspector": .project("own/alpha"),
        ]
        let cases: [(String, AppInventoryView.Tab, AppInventoryFixture)] = [
            ("security-action", .security, .init(security: security, projects: projects, autopilot: autopilot, inspected: .finding("id-own/alpha"))),
            ("security-other", .security, .init(security: security, projects: projects, autopilot: autopilot, filter: .other)),
            ("security-link", .security, .init(security: security, projects: projects, autopilot: autopilot)),
            ("security-incomplete", .security, .init(security: incomplete, projects: projects, autopilot: autopilot, inspected: .finding("id-own/alpha"))),
            ("security-dotfiles", .security, .init(security: security, projects: projects, autopilot: autopilot, filter: .other)),
            ("security-posture", .security, .init(security: security, projects: projects, autopilot: autopilot, filter: .posture)),
            ("projects", .projects, .init(security: security, projects: projects, autopilot: autopilot, autopilotExpanded: true)),
            ("projects-inspector", .projects, .init(security: security, projects: projects, autopilot: autopilot)),
            ("projects-event", .projects, .init(security: security, projects: projects, autopilot: autopilot, inspected: .event("auto-commit:abc1234|2026-12-20T09:32:00|own/alpha: updated 2 packages"), autopilotExpanded: true)),
            ("needs-you", .actionQueue, .init(security: security, projects: projects, autopilot: autopilot)),
        ]
        try await draw(cases, routes: routes)
    }

    /// Draws each case once, in turn in light at the default width and in dark at the narrow one. To keep the images, it draws
    /// three widths in both appearances. `routes` holds the selected project or target of a case.
    static func draw(_ cases: [(String, AppInventoryView.Tab, AppInventoryFixture)], routes: [String: SjelRoute] = [:]) async throws {
        // 890 is the page width in the default window. 640 is near the smallest.
        typealias Look = (String, CGFloat, ColorScheme)
        let every: [Look] = [("wide", 1200, .light), ("wide", 1200, .dark), ("default", 890, .light), ("default", 890, .dark),
                             ("narrow", 640, .light), ("narrow", 640, .dark)]
        let inTurn: [[Look]] = [[("default", 890, .light)], [("narrow", 640, .dark)]]
        for (index, (name, tab, fixture)) in cases.enumerated() {
            for (layout, width, scheme) in TodaySnapshotTests.keepsImages ? every : inTurn[index % 2] {
                let navigator = SjelNavigator()
                if let route = routes[name] { navigator.open(route) }
                let view = AppInventoryView(tab: tab, fixture: fixture).environment(navigator)
                let image = try #require(await render(view, width: width, scheme: scheme))
                let label = "\(name)-\(layout)-\(scheme == .dark ? "dark" : "light")"
                #expect(TodaySnapshotTests.colors(in: image) > 20, "\(label) is blank")
                try TodaySnapshotTests.save(image, as: label)
            }
        }
    }

    /// `cacheDisplay` leaves out glass and what shares its layer. For images to look at, the window server draws the window.
    /// The process may capture its own windows without the screen recording permission.
    /// macOS refuses this while the screen is locked. `SJEL_SNAPSHOT_PLAIN=1` then saves the images of `cacheDisplay`, without glass.
    static func render(_ view: some View, width: CGFloat, scheme: ColorScheme) async throws -> NSBitmapImageRep? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["SJEL_SNAPSHOT_DIR"] != nil, environment["SJEL_SNAPSHOT_PLAIN"] == nil else {
            return TodaySnapshotTests.render(view, width: width, scheme: scheme)
        }
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true)
            .background(SjelSurface.canvas).environment(\.colorScheme, scheme)
            // The window never gets the focus. Without this, its glass buttons look disabled.
            .environment(\.appearsActive, true))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: 100), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(400))
        let content = try await SCShareableContent.currentProcess
        guard let shared = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * 2)
        configuration.height = Int(window.frame.height * 2)
        configuration.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: .init(desktopIndependentWindow: shared), configuration: configuration)
        return NSBitmapImageRep(cgImage: image)
    }

    private static let autopilotJSON = #"""
    {"last_run": "2026-12-20T09:30:00", "unseen": 1, "events": [
      {"key": "watch-vuln:clients/gamma:ws", "kind": "watch", "severity": "action", "title": "clients/gamma: ws has a high advisory",
       "detail": "Fixed in 8.23.0.", "project": "clients/gamma", "time": "2026-12-20T09:31:00", "seen": false},
      {"key": "auto-commit:abc1234", "kind": "auto", "severity": "info", "title": "own/alpha: updated 2 packages", "detail": "fixed 1.1, plain 1.2",
       "project": "own/alpha", "time": "2026-12-20T09:32:00", "seen": true, "repo": "/sample/alpha", "commit": "abc1234",
       "check": "bun test", "files": ["package.json", "bun.lock"], "verification": ["CVE-2026-2 is no longer listed."]}]}
    """#

    private static let projectsJSON = #"""
    {"checked_live_updates": true, "total_projects": 3, "projects_with_updates": 1, "update_all_count": 2,
     "groups": [{"name": "Personal & Home", "project_count": 2, "security_updates": 1, "routine_updates": 2}, {"name": "Clients", "project_count": 1}],
     "projects": [
      {"name": "own/alpha", "display_name": "own/alpha", "group": "Personal & Home", "policy": "auto", "path": "/sample/alpha", "ecosystems": ["Bun", "Cargo"],
       "branch": "main", "dirty_count": 3, "last_commit": "2026-12-18", "security_verdict": "update", "security_note": "Waits for the next release.",
       "waiting_update_count": 1, "updates": [
        {"package": "fixed", "current": "1.0.0", "latest": "1.1.0", "ecosystem": "npm", "kind": "security", "severity": "high", "vuln": "CVE-2026-2", "risk": "safe", "route": "automatic", "impact_reasons": ["Fixes CVE-2026-2"], "changelog_url": "https://example.com/fixed"},
        {"package": "@sample/a-long-package-name", "current": "4.8.0", "latest": "5.0.0", "ecosystem": "npm", "kind": "routine", "risk": "breaking", "route": "routine", "impact_reasons": ["Major version bump"], "is_dev": true},
        {"package": "held", "current": "2.0.0", "latest": "2.0.1", "ecosystem": "cargo", "kind": "security", "severity": "medium", "risk": "review", "auto_updatable": false, "route": "upstream", "reason": "Waits for a release of its parent package."}]},
      {"name": "own/beta", "display_name": "own/beta", "group": "Personal & Home", "policy": "auto", "path": "/sample/beta", "ecosystems": ["uv"], "branch": "main", "last_commit": "2026-11-02", "updates": []},
      {"name": "clients/gamma", "display_name": "clients/gamma", "group": "Clients", "policy": "watch", "path": "/sample/gamma", "ecosystems": ["npm"], "branch": "main", "last_commit": "2026-12-01", "updates": []}]}
    """#
}
