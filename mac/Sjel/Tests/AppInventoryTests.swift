import Foundation
import Testing
@testable import Sjel

struct AppInventoryTests {
    @Test static func securityReportLocation() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = root.appending(path: SjelPaths.securityRelativePath)
        let setting = root.appending(path: "security-reports")
        #expect(SjelPaths.reportFolder(notes: notes, setting: setting) == notes)
        for invalid in ["", "relative", "/one\n/two"] {
            try invalid.write(to: setting, atomically: true, encoding: .utf8)
            #expect(SjelPaths.reportFolder(notes: notes, setting: setting) == notes)
        }
        let reports = root.appending(path: "Security reports")
        try (reports.path + "\n").write(to: setting, atomically: true, encoding: .utf8)
        #expect(SjelPaths.reportFolder(notes: notes, setting: setting).path == reports.path)
        #expect(SjelPaths.securityReports(for: root) == notes)
    }

    @Test static func main() throws {
        testBrewInfoAndOutdatedParsing()
        testSecurityTargetsParsing()
        try testSecurityRemediateDryRunEndToEnd()
        try testQueue()
        try testSubprocessCapture()
        try testManualGroupsAndProgress()
        print("Passed AppInventoryTests: Brew, scan, remediation dry-run, and process capture.")
    }

    private static func testQueue() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try String(contentsOf: TestPaths.repo.appending(path: "security/fixtures/decisions-v2.json"), encoding: .utf8)
        let original = SecurityDigestSummary.decode(Data(fixture.utf8))!
        let now = Date(timeIntervalSince1970: 1767225600)
        #expect(original.coverageIssue(now: now) == nil)
        #expect(original.coverageIssue(now: now.addingTimeInterval(172801)) != nil)
        #expect(original.coverageIssue(now: now.addingTimeInterval(-1)) != nil)
        // Reject another version or none, rather than guess what the fields mean.
        let unknown = fixture.replacingOccurrences(of: #""schema_version": 2"#, with: #""schema_version": 3"#)
        #expect(unknown != fixture && SecurityDigestSummary.decode(Data(unknown.utf8)) == nil)
        let unversioned = fixture.replacingOccurrences(of: #""schema_version": 2,"#, with: "")
        #expect(unversioned != fixture && SecurityDigestSummary.decode(Data(unversioned.utf8)) == nil)

        let fresh = fixture.replacingOccurrences(of: "1767225600", with: String(Int(Date.now.timeIntervalSince1970)))
        let snapshot = folder.appending(path: SecurityDigestSummary.fileName)
        try Data(fresh.utf8).write(to: snapshot)
        try Data(#"{"scanned":"now","errors":[],"generation":"fixture"}"#.utf8).write(to: folder.appending(path: "scan.json"))
        // The fixture routes one update to each of: you, upstream, automatic, report.
        let queue = SecurityDecisions.load(folder: folder)
        #expect(queue.issue == nil && queue.badge == 2 && queue.count == 2, "issue \(queue.issue ?? "nil"), badge \(queue.badge)")
        #expect(queue.triage.manual.map(\.package) == ["manual"])
        #expect(queue.triage.manual.first?.reason.hasPrefix("No automatic update exists") == true)
        #expect(queue.triage.waitingUpstream.map(\.package) == ["waiting"])
        #expect(queue.triage.reportOnly == 1 && queue.triage.automatic == 1)
        #expect(queue.headline == "Decide on example and manual", "\(queue.headline ?? "nil")")
        #expect(SecurityDecisions(scan: nil, projects: nil, autopilot: nil).headline == nil)
        #expect(queue.scan?.targets.isEmpty == true)
        try Data(#"{"events":[{"kind":"prepared","key":"fix","prepared":"own/auto:manual:1.0.1"}]}"#.utf8)
            .write(to: folder.appending(path: "autopilot.json"))
        let prepared = SecurityDecisions.load(folder: folder)
        #expect(prepared.triage.manual.isEmpty && prepared.badge == 2)
        try Data(fresh.replacingOccurrences(of: #""projects": ["#, with: #""unused": ["#)
            .replacingOccurrences(of: #""groups": ["#, with: #""projects": null, "groups": ["#).utf8).write(to: snapshot)
        #expect(SecurityDecisions.load(folder: folder).issue != nil, "Unknown projects must ask for a refresh")
        try Data(fresh.utf8).write(to: snapshot)
        try Data(#"{"scanned":"now","errors":[],"generation":"other"}"#.utf8).write(to: folder.appending(path: "scan.json"))
        #expect(SecurityDecisions.load(folder: folder).issue != nil)
    }

    private static func testManualGroupsAndProgress() throws {
        // Fixes in one project share a card and state their common reason once.
        let json = """
        {"projects":[
          {"name":"atlas","policy":"auto","updates":[
            {"package":"ws","kind":"security","current":"8.21.0","latest":"8.23.0","severity":"high","auto_updatable":false,"route":"you","reason":"Raise it."},
            {"package":"zod","kind":"security","current":"4.5.4","latest":"4.6.6","severity":"high","auto_updatable":false,"route":"you","reason":"Raise it."},
            {"package":"flutter","kind":"security","current":"3.38.1","latest":"3.41.0","severity":"critical","auto_updatable":false,"route":"you","reason":"Raise it."}]},
          {"name":"other","policy":"auto","updates":[
            {"package":"a","kind":"security","current":"1","latest":"2","severity":"high","auto_updatable":false,"route":"you","reason":"Pinned by the lockfile."}]}]}
        """
        let queue = SecurityDecisions(scan: nil, projects: AppInventoryScanner.parseProjectsOverviewJSON(Data(json.utf8)), autopilot: nil)
        let groups = queue.manualGroups
        #expect(groups.map(\.projects) == [["atlas"], ["other"]], "\(groups.map(\.projects))")
        #expect(groups[0].fixes.count == 3 && groups[0].critical && groups[0].reason != nil)
        #expect(groups[1].reason == "Pinned by the lockfile.")

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "progress.json")
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let started = format.string(from: Date.now.addingTimeInterval(-60))
        let progress = """
        {"schema_version":1,"pid":4242,"started":"\(started)","stage":"overview","label":"Checking projects for updates",
         "index":2,"total":11,"stage_started":"\(started)","expected_seconds":300}
        """
        try Data(progress.utf8).write(to: file)
        let live = AutopilotProgress.load(from: file, isAlive: { _ in true })
        #expect(live?.label == "Checking projects for updates" && live?.fractionDone == 1.0 / 11)
        #expect((live?.secondsLeft()).map { $0 > 200 && $0 < 250 } == true, "\(String(describing: live?.secondsLeft()))")
        #expect(AutopilotProgress.load(from: file, isAlive: { _ in false }) == nil, "A dead run must not show as running.")
        try Data(progress.replacingOccurrences(of: "\"schema_version\":1", with: "\"schema_version\":2").utf8).write(to: file)
        #expect(AutopilotProgress.load(from: file, isAlive: { _ in true }) == nil)
    }

    private static func testSubprocessCapture() throws {
        // stderr fills a pipe before the child prints anything on stdout.
        let argument = "O'Brien & Sons"
        let rex = RexPane.arguments(["security/review", argument], directory: URL(fileURLWithPath: "/tmp"))
        #expect(rex == ["run", "--keep-open", "--interactive", "--cwd", "/tmp", "--label", "sjel-review", "--", "security/review", argument])
        let quoted = try Subprocess.run("/usr/bin/printf", arguments: ["%s", argument])
        #expect(String(decoding: quoted.stdout, as: UTF8.self) == argument)
        let bytes = 1_048_576
        let verbose = "/bin/dd if=/dev/zero bs=\(bytes) count=1 >&2 2>/dev/null"
        let separate = try Subprocess.run("/bin/sh", arguments: ["-c", verbose + "; printf '{\"ok\":true}'"])
        #expect(separate.exitCode == 0 && separate.stdoutText == #"{"ok":true}"#)
        #expect(separate.stderr.count == bytes)

        let inherited = try Subprocess.run("/bin/sh", arguments: ["-c", #"printf '%s' "$HOME""#])
        if let home = ProcessInfo.processInfo.environment["HOME"] {
            #expect(inherited.exitCode == 0 && inherited.stdoutText == home, "Default launch must inherit HOME")
        }

        let stderrOnly = try Subprocess.run("/bin/sh", arguments: ["-c", verbose + "; exit 19"], capture: .stderrOnly)
        #expect(stderrOnly.exitCode == 19 && stderrOnly.stdout.isEmpty && stderrOnly.stderr.count == bytes)

        let files = FileManager.default
        let directory = files.temporaryDirectory.appending(path: "capture-test-\(UUID())")
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        try Data("fixture\n".utf8).write(to: directory.appending(path: "marker"))
        let merged = try Subprocess.run(
            "/bin/sh", arguments: ["-c", #"printf '%s\n' "$SJEL_TEST"; /bin/cat marker >&2; printf 'end\n'; exit 7"#],
            in: directory, environment: ["SJEL_TEST": "start"], capture: .combined
        )
        #expect(merged.exitCode == 7 && merged.stderr.isEmpty)
        #expect(merged.stdoutText == "start\nfixture\nend\n", "Got \(merged.stdoutText.debugDescription)")
    }

    private static func testBrewInfoAndOutdatedParsing() {
        let outdatedJSON = """
        {
          "formulae": [{"name": "ffmpeg", "current_version": "7.1.1"}],
          "casks": [{"name": "obsidian", "current_version": "1.8.0"}]
        }
        """.data(using: .utf8)!

        let infoJSON = """
        {
          "formulae": [
            {"name": "ffmpeg", "homepage": "https://ffmpeg.org", "deprecated": false, "installed": [{"version": "7.1"}], "dependencies": []},
            {"name": "yt-dlp", "homepage": "https://github.com/yt-dlp/yt-dlp", "deprecated": false, "installed": [{"version": "2026.1"}], "dependencies": ["ffmpeg"]},
            {"name": "ripgrep", "homepage": "https://github.com/BurntSushi/ripgrep", "deprecated": false, "installed": [{"version": "14.1.0"}], "dependencies": []}
          ],
          "casks": [
            {"token": "obsidian", "version": "1.7.7", "installed": "1.7.7", "homepage": "https://obsidian.md", "deprecated": false, "artifacts": [{"app": ["Obsidian.app"], "target": "/Applications/Obsidian.app"}]}
          ]
        }
        """.data(using: .utf8)!

        let outdated = AppInventoryScanner.parseBrewOutdatedJSON(outdatedJSON)
        let plan = AppInventoryScanner.parseBrewPlanJSON(#"{"ffmpeg": {"risk": "review", "bump": "patch", "reasons": ["Used by 1 installed tool(s): yt-dlp"]}}"#.data(using: .utf8)!)
        let packages = AppInventoryScanner.parseBrewInfoJSON(
            infoJSON,
            outdatedMap: outdated,
            formulaRisk: plan,
            runningAppNames: ["obsidian.app"]
        )
        #expect(packages.count == 4, "Expected 4 brew packages")
        let outdatedList = packages.filter(\.isOutdated)
        #expect(outdatedList.count == 2, "Expected 2 outdated packages")
        let ffmpeg = outdatedList.first { $0.name == "ffmpeg" }!
        #expect(ffmpeg.latestVersion == "7.1.1")
        #expect(ffmpeg.usedBy == ["yt-dlp"], "Expected yt-dlp as reverse dependent of ffmpeg")
        #expect(ffmpeg.risk == .review, "Formula with reverse dependents should be review risk")
        #expect(ffmpeg.bump == "patch" && ffmpeg.impactReasons.first?.contains("yt-dlp") == true)
        let noPlan = AppInventoryScanner.parseBrewInfoJSON(infoJSON, outdatedMap: outdated)
        #expect(noPlan.first { $0.name == "ffmpeg" }?.risk == .review, "Without the Python plan a formula is review")
        let obsidian = outdatedList.first { $0.name == "obsidian" }!
        #expect(obsidian.isCask && obsidian.latestVersion == "1.8.0")
        #expect(obsidian.isRunningApp, "Running Obsidian.app should be flagged")
        #expect(obsidian.risk == .review, "Running cask should be review risk")

        let snapshot = AppInventorySnapshot(brewPackages: packages)
        #expect(snapshot.caskOwners.owner(name: "Obsidian", path: "/Applications/Obsidian.app").cask?.name == "obsidian")

        // Verify snooze pin marks Brew package as snoozed
        let pin = UpdatePinItem(id: "p1", scope: "brew", target: "", package: "obsidian", version: "1.8.0", reason: "hold", created: nil)
        let pinnedPackages = AppInventoryScanner.parseBrewInfoJSON(infoJSON, outdatedMap: outdated, pins: [pin])
        #expect(pinnedPackages.first { $0.name == "obsidian" }?.snoozed == true)

        // Verify usage status, shell history parsing, orphan/unused CLI detection, and Radar parsing
        let now = Date()
        #expect(AppUsageStatus.from(lastUsed: now.addingTimeInterval(-5 * 86_400), now: now) == .active)
        #expect(AppUsageStatus.from(lastUsed: now.addingTimeInterval(-60 * 86_400), now: now) == .rare)
        #expect(AppUsageStatus.from(lastUsed: now.addingTimeInterval(-120 * 86_400), now: now) == .unused)
        #expect(AppUsageStatus.from(lastUsed: nil, now: now) == .unused)

        let histURL = FileManager.default.temporaryDirectory.appending(path: "zsh-hist-\(UUID().uuidString)")
        try? ": 1700000001:0;ripgrep foo\n: 1700000002:0;sudo ripgrep bar\nffmpeg -i a.mp4\n".write(to: histURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: histURL) }
        let histCounts = AppInventoryScanner.readShellCommandCounts(historyURL: histURL)
        #expect(histCounts["ripgrep"] == 2 && histCounts["ffmpeg"] == 1)

        let orphanJSON = """
        {
          "formulae": [
            {"name": "libunused", "installed": [{"version": "1.0", "installed_on_request": false, "installed_as_dependency": true}], "dependencies": []},
            {"name": "forgotten-cli", "installed": [{"version": "1.0", "installed_on_request": true, "installed_as_dependency": false}], "dependencies": []}
          ],
          "casks": []
        }
        """.data(using: .utf8)!
        let parsedOrphans = AppInventoryScanner.parseBrewInfoJSON(orphanJSON, outdatedMap: [:], shellCommandCounts: histCounts)
        #expect(parsedOrphans.first { $0.name == "libunused" }?.isOrphanDependency == true)
        #expect(parsedOrphans.first { $0.name == "forgotten-cli" }?.isUnusedLeaf == true)

        let radarMD = """
        # Tooling Radar
        | Tool | Category | Status | Replaces | Brew | URL | Notes |
        |---|---|---|---|---|---|---|
        | ghostty | Terminal | watching | iTerm2 | ghostty | https://ghostty.org | GPU terminal |
        """
        let radar = AppInventoryScanner.parseToolingRadar(radarMD)
        #expect(radar.count == 1 && radar[0].tool == "ghostty" && radar[0].replaces == "iTerm2")

        // Shape of `feed-triage preview --json`.
        let feedJSON = #"[{"id":"abc","title":"Zed 1.0","link":"https://zed.dev","feed":"HN","score":0.9,"why_matched":["editor","rust"]}]"#.data(using: .utf8)!
        let feedItems = AppInventoryScanner.parseFeedTriageJSON(feedJSON)
        #expect(feedItems.count == 1 && feedItems[0].whyMatched == ["editor", "rust"] && feedItems[0].url == "https://zed.dev")

        let uvTools = AppInventoryScanner.parseUVToolList("ruff v0.8.4\n- ruff\nhttpie v3.2.4\n- http\n")
        #expect(uvTools.count == 2 && uvTools[0].name == "ruff" && uvTools[0].installedVersion == "0.8.4")

        let npmGlobal = AppInventoryScanner.parseGlobalNpmJSON(#"{"dependencies":{"npm":{"version":"10.0"},"typescript":{"version":"5.7.2"}}}"#.data(using: .utf8)!)
        #expect(npmGlobal.count == 1 && npmGlobal[0].name == "typescript" && npmGlobal[0].installedVersion == "5.7.2")

        let bunGlobal = AppInventoryScanner.parseGlobalBunPackageJSON(#"{"dependencies":{"@mariozechner/pi-coding-agent":"^0.40.0"}}"#.data(using: .utf8)!)
        #expect(bunGlobal.count == 1 && bunGlobal[0].name == "@mariozechner/pi-coding-agent" && bunGlobal[0].installedVersion == "0.40.0")

        let uvPythons = AppInventoryScanner.parseUVPythonList(Data(#"""
            [{"key":"cpython-3.15.3-macos-aarch64-none","version":"3.15.3","path":"/opt/homebrew/bin/python3"},
             {"key":"cpython-3.13.4-macos-aarch64-none","version":"3.13.4","path":"/u/.local/share/uv/python/cpython-3.13.4/bin/python3.13"},
             {"key":"cpython-3.13.4-macos-aarch64-none","version":"3.13.4","path":"/u/.local/share/uv/python/cpython-3.13/bin/python3.13"}]
            """#.utf8), managedDir: "/u/.local/share/uv/python")
        #expect(uvPythons.map(\.installedVersion) == ["3.13.4"], "Only uv-managed interpreters, once per key")

        let masOutdated = AppInventoryScanner.parseMasOutdated("497799835  Xcode  (27.2 -> 27.3)\n361285480 Keynote (16.0)\n")
        #expect(masOutdated == ["497799835": "27.3"])
        let masApps = AppInventoryScanner.parseMasList(
            #"{"adamID":497799835,"name":"Xcode","version":"27.2","bundleID":"com.apple.dt.Xcode","path":"/Applications/Xcode.app"}"# + "\n",
            outdated: masOutdated
        )
        #expect(masApps.count == 1 && masApps[0].isOutdated && masApps[0].latestVersion == "27.3")

        let zed = AppInventoryScanner.parseZedExtensionTOML("id = \"toml\"\nname = \"TOML\"\nversion = \"1.1.0\"\n", id: "toml", path: "/z/toml")
        #expect(zed.name == "TOML" && zed.installedVersion == "1.1.0")
        let vscode = AppInventoryScanner.parseVSCodeExtensionsJSON(
            Data(#"[{"identifier":{"id":"rust-lang.rust-analyzer"},"version":"0.3.2","location":{"path":"/e/ra"}}]"#.utf8),
            manager: .cursorExtension
        )
        #expect(vscode.count == 1 && vscode[0].name == "rust-lang.rust-analyzer" && vscode[0].manager == .cursorExtension)
        let plugin = AppInventoryScanner.parseObsidianPluginManifest(Data(#"{"id":"feed-bases","name":"Feed Bases","version":"0.2.0"}"#.utf8), enabled: false, path: "/p")
        #expect(plugin?.name == "Feed Bases" && plugin?.detail.contains("disabled") == true)
    }

    private static func testSecurityTargetsParsing() {
        // Header and quoting as Python's csv.DictWriter writes them (CRLF, quoted commas).
        let csv = "name,kind,path,visibility,gatekeeper,components,critical,high,medium,low,unknown,secrets,error\r\n"
            + "obsidian/pi-learn,repo,/x/pi-learn,public,,24,0,1,0,0,0,5,\r\n"
            + "Vorssaint,app,/Applications/Vorssaint.app,,notarized-developer-id,2,0,0,0,0,0,-1,\r\n"
            + "\"Odd, Name\",app,/a,,rejected,10,1,2,0,0,0,-1,\"grype said \"\"no\"\"\"\r\n"
        let targets = AppInventoryScanner.parseSecurityTargets(csv)
        #expect(targets.count == 3, "Expected 3 targets")
        #expect(targets[0].name == "obsidian/pi-learn" && targets[0].visibility == "public" && targets[0].secrets == 5)
        #expect(targets[0].criticalHigh == 1 && targets[0].isScannable)
        #expect(!targets[1].isScannable && targets[1].secrets == -1, "2 components is not scannable")
        #expect(targets[2].name == "Odd, Name" && targets[2].error == "grype said \"no\"" && targets[2].criticalHigh == 3)

        let folder = FileManager.default.temporaryDirectory.appending(path: "security-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? csv.write(to: folder.appending(path: "targets.csv"), atomically: true, encoding: .utf8)
        try? #"{"scanned": "2026-11-24T11:11:38", "findings": 1300, "urgent_findings": 3, "kev_findings": 1, "malicious_findings": 1, "secrets": 104, "public_repo_secrets": 12, "supply_chain_issues": 4, "posture_issues": 2, "verdict_alerts": 2, "delta": {"team_id_changes": 1, "new_persistence_items": 1, "modified_persistence_items": 0, "new_exposed_listeners": 2}, "errors": []}"#
            .write(to: folder.appending(path: "scan.json"), atomically: true, encoding: .utf8)
        let summary = AppInventoryScanner.loadSecurityScan(folder: folder)
        #expect(summary?.findings == 1300 && summary?.publicRepoSecrets == 12 && summary?.targets.count == 3)
        #expect(summary?.urgentFindings == 3 && summary?.maliciousFindings == 1 && summary?.kevFindings == 1)
        #expect(summary?.supplyChainIssues == 4 && summary?.postureIssues == 2 && summary?.verdictAlerts == 2)
        #expect(summary?.teamIDChanges == 1 && summary?.newPersistenceItems == 1 && summary?.newExposedListeners == 2)
        #expect(AppInventoryScanner.loadSecurityScan(folder: folder.appending(path: "missing")) == nil)
        #expect(summary?.hasEvidence == true)
        #expect(AppInventoryScanner.loadSecurityScan(folder: folder, includeEvidence: false)?.hasEvidence == false,
                "The quick load must say its filter counts are not ready")

        #expect(summary?.hasCompleteReport == false)
        #expect(SecurityDigestSummary.decode(Data("{}".utf8)) == nil)
        #expect(SecurityDigestSummary.decode(Data(#"{"status":"clean","actionable_count":0}"#.utf8)) == nil)
        let timestamp = Int(Date.now.timeIntervalSince1970)
        let clean = Data("""
        {"schema_version":2,"generation":"fixture","scan_errors":0,"status":"clean","actionable_count":0,"action_items":[],
         "scope_times":{"repos":\(timestamp),"apps":\(timestamp),"installed":\(timestamp),"posture":\(timestamp)}}
        """.utf8)
        var report = SecurityScanSummary(scanned: "2026-12-14T08:30:00")
        report.digest = SecurityDigestSummary.decode(Data(#"{"status":"clean","actionable_count":0,"action_items":[]}"#.utf8))
        #expect(report.digest == nil && !report.hasCompleteReport, "An unversioned snapshot is rejected")
        report.digest = SecurityDigestSummary.decode(clean)
        #expect(report.hasCompleteReport)
        report.errors = ["Scan failed"]
        #expect(!report.hasCompleteReport)
        report.errors = []
        report.digest = SecurityDigestSummary.decode(Data(#"{"schema_version":2,"generation":"g","scan_errors":0,"scope_times":{},"status":"urgent","actionable_count":13,"action_items":[]}"#.utf8))
        #expect(report.digest != nil && !report.hasCompleteReport, "13 counted, 0 listed")

        // The header names the oldest scope after a targeted rescan moved only the overall time.
        func scoped(_ times: [String: Int]) -> SecurityDigestSummary? {
            let json = times.map { "\"\($0.key)\":\($0.value)" }.joined(separator: ",")
            return SecurityDigestSummary.decode(Data("""
            {"schema_version":2,"generation":"g","scan_errors":0,"status":"clean","actionable_count":0,"action_items":[],"scope_times":{\(json)}}
            """.utf8))
        }
        let scanned = Int(report.scannedDate!.timeIntervalSince1970)
        report.digest = scoped(["repos": scanned - 60, "apps": scanned - 60, "installed": scanned - 60, "posture": scanned - 60])
        #expect(!report.scannedLabel.contains("·"), "A full scan's label has no scope suffix: \(report.scannedLabel)")
        report.digest = scoped(["repos": scanned - 3 * 86400, "apps": scanned, "installed": scanned, "posture": scanned])
        #expect(report.scannedLabel.contains("· projects last scanned"), "Got \(report.scannedLabel)")
        report.digest = scoped(["repos": scanned, "apps": scanned, "installed": scanned])
        #expect(report.scannedLabel.hasSuffix("· Mac settings never fully scanned"), "Got \(report.scannedLabel)")

        // decisions.json, when present, owns the count: it already applied verdicts and noise rules.
        try? #"{"schema_version": 2, "scan_errors": 0, "actionable_count": 1, "action_items": [{"target": "vault-history.git", "title": "Possible aws-access-token", "why": "w", "action_command": "c", "score": 70, "hard_gate": false, "auto_fixable": false}]}"#
            .write(to: folder.appending(path: SecurityDigestSummary.fileName), atomically: true, encoding: .utf8)
        let digested = AppInventoryScanner.loadSecurityScan(folder: folder)
        #expect(digested?.digest?.items.count == 1)
        #expect(digested?.digest?.items.first?.target == "vault-history.git" && digested?.digest?.items.first?.score == 70)
        try? FileManager.default.removeItem(at: folder.appending(path: SecurityDigestSummary.fileName))

        // Verify verdicts and findings.
        let findingsCSV = "target,package,version,vuln,severity,fixed_in,epss,url,source,kev,malicious,priority\n"
            + "Odd, Name,libfoo,1.0,CVE-2026-1,critical,1.1,0.2,https://example,grype,true,false,urgent\n"
        let secMD = "## Verdicts\n| Target | Verdict | Notes |\n|---|---|---|\n| obsidian/pi-learn | accept | test fixtures |\n"
        try? findingsCSV.write(to: folder.appending(path: "findings.csv"), atomically: true, encoding: .utf8)
        try? secMD.write(to: folder.appending(path: "Security.md"), atomically: true, encoding: .utf8)
        let triaged = AppInventoryScanner.loadSecurityScan(folder: folder)
        #expect(triaged?.verdicts["obsidian/pi-learn"]?.verdict == "accept")
        #expect(triaged?.evidence?.reviewedTargets.contains { $0.name == "obsidian/pi-learn" } == true, "An accepted target counts as reviewed")

        let deltaJSON = """
        {
          "team_id_changes": [{"target": "Foo.app", "from": "AAA", "to": "BBB"}],
          "new_persistence_items": [{"scope": "btm-login-item", "label": "Helper", "path": "file:///App"}],
          "modified_persistence_items": [],
          "new_exposed_listeners": [{"subject": "node (pid 12, me)", "detail": "listening on *:3000"}],
          "verdict_alerts": [{"target": "Old", "kind": "verdict-expired", "detail": "revisit 2026-01-01"}]
        }
        """
        try? deltaJSON.write(to: folder.appending(path: "delta.json"), atomically: true, encoding: .utf8)
        let withDelta = AppInventoryScanner.loadSecurityScan(folder: folder)
        #expect(withDelta?.deltaDetails.teamIDChanges.count == 1)
        #expect(withDelta?.deltaDetails.newPersistence.count == 1)

        let digestJSON = """
        {
          "schema_version": 2,
          "scan_errors": 0,
          "action_items": [],
          "status": "attention",
          "headline": "1 safe Mac setting ready to auto-harden.",
          "should_notify": false,
          "actionable_count": 1,
          "untriaged_public_repo_secrets": 0,
          "suppressed_total": 42,
          "auto_harden_candidates": [{"kind": "pkg-config", "target": "npmrc", "path": "~/.npmrc"}]
        }
        """
        try? digestJSON.write(to: folder.appending(path: SecurityDigestSummary.fileName), atomically: true, encoding: .utf8)
        let withDigest = AppInventoryScanner.loadSecurityScan(folder: folder)
        #expect(withDigest?.digest?.status == "attention")
        #expect(withDigest?.digest?.autoHardenCount == 1)
        #expect(withDigest?.digest?.suppressedTotal == 42)
        #expect(withDigest?.digest?.untriagedPublicRepoSecrets == 0)

        let projectsJSON = """
        {
          "checked_live_updates": true,
          "total_projects": 1,
          "projects_with_updates": 1,
          "total_security_updates": 1,
          "total_routine_updates": 2,
          "groups": [{"name": "Obsidian Plugins", "project_count": 1, "projects_with_updates": 1, "security_updates": 1, "routine_updates": 2}],
          "projects": [{
            "name": "obsidian/pi-learn",
            "display_name": "obsidian/pi-learn",
            "group": "Obsidian Plugins",
            "path": "/Users/test/Developer/obsidian/pi-learn",
            "is_subproject": false,
            "ecosystems": ["Bun"],
            "branch": "main",
            "dirty_count": 0,
            "ahead_count": 0,
            "last_commit": "2026-12-11",
            "security_verdict": "ok",
            "security_note": "clean",
            "security_update_count": 1,
            "routine_update_count": 2,
            "safe_update_count": 1,
            "review_update_count": 1,
            "breaking_update_count": 0,
            "smoke_test_command": "bun test",
            "updates": [{"package": "css-what", "current": "8.0.0", "latest": "8.1.0", "ecosystem": "osv", "kind": "security", "severity": "medium", "vuln": "CVE-2026-1", "risk": "review", "bump": "minor", "impact_reasons": ["Minor version bump"], "changelog_url": "https://www.npmjs.com/package/css-what", "is_dev": false, "snoozed": false}],
            "upgrade_command": "cd ~/Developer/obsidian/pi-learn && bun update",
            "update_check_note": ""
          }]
        }
        """.data(using: .utf8)!
        let parsedProjects = AppInventoryScanner.parseProjectsOverviewJSON(projectsJSON)
        #expect(parsedProjects?.totalProjects == 1)
        #expect(parsedProjects?.groups.first?.name == "Obsidian Plugins")
        #expect(parsedProjects?.projects.first?.smokeTestCommand == "bun test")
        #expect(parsedProjects?.projects.first?.updates.first?.package == "css-what")
        #expect(parsedProjects?.projects.first?.updates.first?.risk == .review)
        #expect(parsedProjects?.projects.first?.updates.first?.bump == "minor")
        #expect(parsedProjects?.projects.first?.updates.first?.changelogURL.contains("npmjs.com") == true)
        #expect(withDelta?.deltaDetails.newExposedListeners.count == 1)
        #expect(withDelta?.deltaDetails.verdictAlerts.count == 1)
        #expect(parsedProjects?.projects.first?.policy == "auto")

        let autopilotJSON = """
        {"last_run": "2026-12-12T09:30:00", "unseen": 1, "summary": {},
         "events": [{"key": "watch-vuln:clients/Acme:ws:CVE-1", "kind": "watch", "severity": "action",
                     "title": "clients/Acme: ws has HIGH CVE-1", "detail": "fixed in 8.23.0",
                     "project": "clients/Acme", "time": "2026-12-12T09:31:00", "seen": false}]}
        """.data(using: .utf8)!
        let pilot = AppInventoryScanner.parseAutopilotJSON(autopilotJSON)
        #expect(pilot?.unseen == 1)
        #expect(pilot?.events.first?.kind == "watch")
        #expect(pilot?.events.first?.seen == false)
        #expect(pilot?.isStale(now: pilot!.lastRunDate!.addingTimeInterval(3600)) == false)
        #expect(pilot?.isStale(now: pilot!.lastRunDate!.addingTimeInterval(3 * 86400)) == true)
        let commitEvent = AppInventoryScanner.parseAutopilotJSON(#"{"events": [{"key": "auto-commit:abc", "repo": "/r", "commit": "abc", "undone": true, "check":"test","verification":["still open"],"files":["bun.lock"]}]}"#.data(using: .utf8)!)
        #expect(commitEvent?.events.first?.verification == ["still open"])
        #expect(commitEvent?.events.first?.files == ["bun.lock"] && commitEvent?.events.first?.check == "test")
        #expect(commitEvent?.events.first?.commit == "abc" && commitEvent?.events.first?.undone == true)
    }

    private static func testSecurityRemediateDryRunEndToEnd() throws {
        let script = TestPaths.repo.appending(path: "security/remediate.py")
        #expect(FileManager.default.fileExists(atPath: script.path), "Missing \(script.path)")

        let temp = FileManager.default.temporaryDirectory.appending(path: "remediate-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        let secMD = temp.appending(path: "Security.md")
        try "# Security\n".write(to: secMD, atomically: true, encoding: .utf8)

        // As in the app: the scripts need the Python version that `security/pyproject.toml` requires.
        let uv = try #require(AppInventoryScanner.findExecutable("uv"), "uv is not installed")
        let run = ["run", "--directory", script.deletingLastPathComponent().path, "remediate.py"]
        let verdictRes = try Subprocess.run(
            uv,
            arguments: run + [
                "verdict",
                "--security-md", secMD.path,
                "--target", "DemoApp",
                "--verdict", "ok",
                "--notes", "checked",
            ]
        )
        #expect(verdictRes.exitCode == 0, "Dry-run verdict failed: \(verdictRes.stderrText)")
        let verdictObj = try JSONSerialization.jsonObject(with: verdictRes.stdout) as? [String: Any]
        #expect(verdictObj?["applied"] as? Bool == false)
        #expect(verdictObj?["changed"] as? Bool == true)
        let afterMD = try String(contentsOf: secMD, encoding: .utf8)
        #expect(afterMD == "# Security\n", "Dry-run must not modify Security.md")

        let schedRes = try Subprocess.run(
            uv,
            arguments: run + [
                "schedule",
                "--action", "enable",
                "--launch-agents-dir", temp.appending(path: "LaunchAgents").path,
                "--state-dir", temp.appending(path: "state").path,
            ]
        )
        #expect(schedRes.exitCode == 0, "Dry-run schedule failed: \(schedRes.stderrText)")
        let schedObj = try JSONSerialization.jsonObject(with: schedRes.stdout) as? [String: Any]
        #expect(schedObj?["applied"] as? Bool == false)
        #expect((schedObj?["diff"] as? String)?.contains("<string>autopilot.py</string>") == true)
    }
}
