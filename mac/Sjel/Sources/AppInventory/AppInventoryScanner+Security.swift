import Foundation

extension AppInventoryScanner {
    /// The dashboard stays in the vault when generated reports move.
    static let securityRelativePath = SjelPaths.securityRelativePath
    static var securityFolder: URL { SjelPaths.securityReports(for: SjelPaths.vault) }
    static let securityDashboard = SjelPaths.securityNotes.appending(path: "Security.md")
    static let securityScript = SjelPaths.repoRoot.appending(path: "security")

    static func loadAutopilot(folder: URL = securityFolder) -> AutopilotStatus? {
        guard let data = try? Data(contentsOf: folder.appending(path: "autopilot.json")) else { return nil }
        return parseAutopilotJSON(data)
    }

    static func parseAutopilotJSON(_ data: Data) -> AutopilotStatus? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let events = (json["events"] as? [[String: Any]] ?? []).map { e in
            AutopilotStatus.Event(
                key: e["key"] as? String ?? "",
                kind: e["kind"] as? String ?? "",
                severity: e["severity"] as? String ?? "info",
                title: e["title"] as? String ?? "",
                detail: e["detail"] as? String ?? "",
                project: e["project"] as? String ?? "",
                time: e["time"] as? String ?? "",
                seen: e["seen"] as? Bool ?? false,
                repo: e["repo"] as? String ?? "",
                commit: e["commit"] as? String ?? "",
                undone: e["undone"] as? Bool ?? false,
                check: e["check"] as? String ?? "",
                knownFailures: e["known_failures"] as? Int ?? 0,
                files: e["files"] as? [String] ?? [],
                verification: e["verification"] as? [String] ?? [],
                branch: e["branch"] as? String ?? "",
                prepared: e["prepared"] as? String ?? ""
            )
        }
        return AutopilotStatus(lastRun: json["last_run"] as? String ?? "", unseen: json["unseen"] as? Int ?? 0, events: events)
    }

    /// Runs `uv run autopilot.py <args>` in the checkout's `security` folder.
    static func runAutopilot(_ arguments: [String]) async -> String? {
        await Task.detached(priority: .utility) {
            guard let uv = findExecutable("uv") else { return "uv is not installed (brew install uv)." }
            let res = runProcess(uv, arguments: ["run", "--directory", securityScript.path, "autopilot.py"] + arguments)
            guard res.exitCode == 0 else {
                return res.stderrText.split(separator: "\n").last.map(String.init) ?? "autopilot.py exited with \(res.exitCode)"
            }
            return nil
        }.value
    }

    /// Today and badges must not parse the detailed CSVs, especially the secret-match inventory.
    static func loadSecurityOverview(folder: URL = securityFolder) -> SecurityScanSummary {
        let digestData = try? Data(contentsOf: folder.appending(path: SecurityDigestSummary.fileName))
        return loadSecurityOverview(folder: folder, digest: digestData.flatMap(SecurityDigestSummary.decode))
    }

    static func loadSecurityOverview(folder: URL, digest: SecurityDigestSummary?) -> SecurityScanSummary {
        var summary = SecurityScanSummary()
        summary.digest = digest
        if let data = try? Data(contentsOf: folder.appending(path: "scan.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            summary.scanned = json["scanned"] as? String ?? ""
            summary.findings = json["findings"] as? Int ?? 0
            summary.urgentFindings = json["urgent_findings"] as? Int ?? 0
            summary.kevFindings = json["kev_findings"] as? Int ?? 0
            summary.maliciousFindings = json["malicious_findings"] as? Int ?? 0
            summary.secrets = json["secrets"] as? Int ?? 0
            summary.publicRepoSecrets = json["public_repo_secrets"] as? Int ?? 0
            summary.supplyChainIssues = json["supply_chain_issues"] as? Int ?? 0
            summary.postureIssues = json["posture_issues"] as? Int ?? 0
            summary.persistenceItems = json["persistence_items"] as? Int ?? 0
            summary.verdictAlerts = json["verdict_alerts"] as? Int ?? 0
            if let delta = json["delta"] as? [String: Any] {
                summary.newPersistenceItems = delta["new_persistence_items"] as? Int ?? 0
                summary.modifiedPersistenceItems = delta["modified_persistence_items"] as? Int ?? 0
                summary.newExposedListeners = delta["new_exposed_listeners"] as? Int ?? 0
                summary.teamIDChanges = delta["team_id_changes"] as? Int ?? 0
            }
            summary.errors = json["errors"] as? [String] ?? ["The scan has no error record."]
            if json["generation"] as? String != summary.digest?.generation {
                summary.errors.append("Scan and digest versions differ. Refresh after the scan finishes.")
            }
        }
        return summary
    }

    static func loadSecurityScan(folder: URL? = nil, includeEvidence: Bool = true) -> SecurityScanSummary? {
        let dashboard = folder?.appending(path: "Security.md") ?? securityDashboard
        let folder = folder ?? securityFolder
        guard let csv = try? String(contentsOf: folder.appending(path: "targets.csv"), encoding: .utf8) else {
            return nil
        }
        var summary = loadSecurityOverview(folder: folder)
        summary.targets = parseSecurityTargets(csv)
        if let secMD = try? String(contentsOf: dashboard, encoding: .utf8) {
            summary.verdicts = parseVerdicts(secMD)
        }
        guard includeEvidence else { return summary }
        func read(_ name: String) -> String { (try? String(contentsOf: folder.appending(path: name), encoding: .utf8)) ?? "" }
        summary.evidence = SecurityEvidence(
            targets: summary.targets, digest: summary.digest, verdicts: summary.verdicts, findings: parseSecurityFindings(read("findings.csv")),
            secrets: parseSecuritySecrets(read("secrets.csv")), supplyChain: parseSupplyChainItems(read("supply_chain.csv"))
        )
        if let postureCSV = try? String(contentsOf: folder.appending(path: "posture.csv"), encoding: .utf8) {
            summary.postureItems = parsePostureItems(postureCSV)
        }
        if let deltaData = try? Data(contentsOf: folder.appending(path: "delta.json")) {
            summary.deltaDetails = parseDeltaJSON(deltaData)
        }
        return summary
    }

    static func parseDeltaJSON(_ data: Data) -> SecurityDeltaDetails {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return SecurityDeltaDetails()
        }
        var details = SecurityDeltaDetails()
        if let list = json["team_id_changes"] as? [[String: Any]] {
            details.teamIDChanges = list.map {
                .init(target: $0["target"] as? String ?? "", from: $0["from"] as? String ?? "", to: $0["to"] as? String ?? "")
            }
        }
        if let list = json["new_persistence_items"] as? [[String: Any]] {
            details.newPersistence = list.map {
                .init(scope: $0["scope"] as? String ?? "", label: $0["label"] as? String ?? "", path: $0["path"] as? String ?? "")
            }
        }
        if let list = json["modified_persistence_items"] as? [[String: Any]] {
            details.modifiedPersistence = list.map {
                .init(scope: $0["scope"] as? String ?? "", label: $0["label"] as? String ?? "", path: $0["path"] as? String ?? "")
            }
        }
        if let list = json["new_exposed_listeners"] as? [[String: Any]] {
            details.newExposedListeners = list.map {
                .init(subject: $0["subject"] as? String ?? "", detail: $0["detail"] as? String ?? "")
            }
        }
        if let list = json["verdict_alerts"] as? [[String: Any]] {
            details.verdictAlerts = list.map {
                .init(target: $0["target"] as? String ?? "", kind: $0["kind"] as? String ?? "", detail: $0["detail"] as? String ?? "")
            }
        }
        return details
    }

    static func loadProjectsOverview(checkUpdates: Bool = false) async -> ProjectsOverviewSnapshot? {
        await Task.detached(priority: .utility) {
            guard let uv = findExecutable("uv") else { return nil }
            var args = ["run", "--directory", securityScript.path, "projects_overview.py", "--json", "--publish-queue"]
            if checkUpdates {
                args.append("--check-updates")
            }
            let res = runProcess(uv, arguments: args)
            guard res.exitCode == 0 else { return nil }
            return parseProjectsOverviewJSON(res.stdout)
        }.value
    }

    static func parseProjectsOverviewJSON(_ data: Data) -> ProjectsOverviewSnapshot? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return parseProjectsOverviewObject(json)
    }

    static func parseProjectsOverviewObject(_ json: [String: Any]) -> ProjectsOverviewSnapshot {
        let rawGroups = json["groups"] as? [[String: Any]] ?? []
        let groups = rawGroups.map { g in
            ProjectGroupSummary(
                name: g["name"] as? String ?? "Other",
                projectCount: g["project_count"] as? Int ?? 0,
                projectsWithUpdates: g["projects_with_updates"] as? Int ?? 0,
                securityUpdates: g["security_updates"] as? Int ?? 0,
                routineUpdates: g["routine_updates"] as? Int ?? 0
            )
        }
        let rawProjects = json["projects"] as? [[String: Any]] ?? []
        let projects = rawProjects.map { p -> DeveloperProjectItem in
            let rawUpdates = p["updates"] as? [[String: Any]] ?? []
            let updates = rawUpdates.map { u in
                ProjectPackageUpdate(
                    package: u["package"] as? String ?? "",
                    current: u["current"] as? String ?? "",
                    latest: u["latest"] as? String ?? "",
                    ecosystem: u["ecosystem"] as? String ?? "",
                    kind: u["kind"] as? String ?? "routine",
                    severity: u["severity"] as? String ?? "",
                    vuln: u["vuln"] as? String ?? "",
                    risk: UpdateRiskLevel(rawOrDefault: u["risk"] as? String ?? "review"),
                    bump: u["bump"] as? String ?? "unknown",
                    impactReasons: u["impact_reasons"] as? [String] ?? [],
                    changelogURL: u["changelog_url"] as? String ?? "",
                    isDev: u["is_dev"] as? Bool ?? false,
                    autoUpdatable: u["auto_updatable"] as? Bool ?? true,
                    ownerPath: u["owner_path"] as? String ?? "",
                    ownerPackage: u["owner_package"] as? String ?? "",
                    ownerLabel: u["owner_label"] as? String ?? "",
                    advisoryURL: u["url"] as? String ?? "",
                    location: u["location"] as? String ?? "",
                    snoozed: u["snoozed"] as? Bool ?? false,
                    route: (u["route"] as? String).flatMap(UpdateRoute.init(rawValue:)),
                    reason: u["reason"] as? String ?? ""
                )
            }
            return DeveloperProjectItem(
                name: p["name"] as? String ?? "",
                displayName: p["display_name"] as? String ?? (p["name"] as? String ?? ""),
                group: p["group"] as? String ?? "Other",
                policy: p["policy"] as? String ?? "auto",
                path: p["path"] as? String ?? "",
                isSubproject: p["is_subproject"] as? Bool ?? false,
                ecosystems: p["ecosystems"] as? [String] ?? [],
                branch: p["branch"] as? String ?? "",
                dirtyCount: p["dirty_count"] as? Int ?? 0,
                aheadCount: p["ahead_count"] as? Int ?? 0,
                lastCommit: p["last_commit"] as? String ?? "",
                isDormant: p["is_dormant"] as? Bool ?? false,
                reclaimableDirs: p["reclaimable_dirs"] as? [String] ?? [],
                reclaimableBytes: Int64(p["reclaimable_bytes"] as? Int ?? 0),
                securityVerdict: p["security_verdict"] as? String ?? "",
                securityNote: p["security_note"] as? String ?? "",
                securityUpdateCount: p["security_update_count"] as? Int ?? 0,
                routineUpdateCount: p["routine_update_count"] as? Int ?? 0,
                waitingUpdateCount: p["waiting_update_count"] as? Int ?? 0,
                smokeTestCommand: p["smoke_test_command"] as? String ?? "",
                updates: updates,
                upgradeCommand: p["upgrade_command"] as? String ?? "",
                updateCheckNote: p["update_check_note"] as? String ?? ""
            )
        }
        return ProjectsOverviewSnapshot(
            checkedLiveUpdates: json["checked_live_updates"] as? Bool ?? false,
            totalProjects: json["total_projects"] as? Int ?? projects.count,
            projectsWithUpdates: json["projects_with_updates"] as? Int ?? 0,
            totalSecurityUpdates: json["total_security_updates"] as? Int ?? 0,
            totalRoutineUpdates: json["total_routine_updates"] as? Int ?? 0,
            totalSafeUpdates: json["total_safe_updates"] as? Int ?? 0,
            updateAllCount: json["update_all_count"] as? Int ?? 0,
            groups: groups,
            projects: projects
        )
    }

    /// Runs `uv run scan.py` (optionally scoped with `--only`) in the checkout’s `security` folder.
    /// With `.repos`, `targets` limits the scan to the repositories that contain these paths.
    static func runSecurityScan(scope: SecurityScanScope = .full, targets: [String] = []) async -> String? {
        await Task.detached(priority: .utility) {
            guard let uv = findExecutable("uv") else { return "uv is not installed (brew install uv)." }
            var args = ["run", "--directory", securityScript.path, "scan.py"]
            if let only = scope.onlyArgument {
                args += ["--only", only]
            }
            if scope == .repos {
                args += targets.flatMap { ["--target", $0] }
            }
            let result = runProcess(uv, arguments: args)
            guard result.exitCode == 0 else {
                return result.stderrText.split(separator: "\n").last.map(String.init) ?? "scan.py exited with \(result.exitCode)"
            }
            return nil
        }.value
    }

    static func parseSecurityTargets(_ csv: String) -> [SecurityTargetItem] {
        let rows = parseCSV(csv)
        guard let header = rows.first else { return [] }
        let index = Dictionary(uniqueKeysWithValues: header.enumerated().map { ($1, $0) })
        func field(_ row: [String], _ name: String) -> String {
            guard let i = index[name], i < row.count else { return "" }
            return row[i]
        }
        func number(_ row: [String], _ name: String) -> Int { Int(field(row, name)) ?? 0 }
        return rows.dropFirst().filter { $0.count > 1 }.map { row in
            SecurityTargetItem(
                name: field(row, "name"),
                kind: field(row, "kind"),
                path: field(row, "path"),
                visibility: field(row, "visibility"),
                gatekeeper: field(row, "gatekeeper"),
                components: number(row, "components"),
                critical: number(row, "critical"),
                high: number(row, "high"),
                medium: number(row, "medium"),
                low: number(row, "low"),
                secrets: Int(field(row, "secrets")) ?? -1,
                error: field(row, "error"),
                version: field(row, "version"),
                teamID: field(row, "team_id"),
                hardenedRuntime: field(row, "hardened_runtime"),
                riskyEntitlements: field(row, "risky_entitlements"),
                supplyChainIssues: number(row, "supply_chain_issues")
            )
        }
    }

    static func parseSecurityFindings(_ csv: String) -> [SecurityFindingItem] {
        let rows = parseCSV(csv)
        guard let header = rows.first else { return [] }
        let index = Dictionary(uniqueKeysWithValues: header.enumerated().map { ($1, $0) })
        let decoder = JSONDecoder()
        func f(_ row: [String], _ name: String) -> String {
            guard let i = index[name], i < row.count else { return "" }
            return row[i]
        }
        func flag(_ row: [String], _ name: String) -> Bool {
            f(row, name).lowercased() == "true"
        }
        return rows.dropFirst().filter { $0.count > 1 }.map { row in
            SecurityFindingItem(
                target: f(row, "target"),
                package: f(row, "package"),
                version: f(row, "version"),
                vuln: f(row, "vuln"),
                severity: f(row, "severity"),
                fixedIn: f(row, "fixed_in"),
                epss: f(row, "epss"),
                url: f(row, "url"),
                source: f(row, "source").isEmpty ? "grype" : f(row, "source"),
                kev: flag(row, "kev"),
                malicious: flag(row, "malicious"),
                priority: f(row, "priority"),
                locations: ([f(row, "location")] + extraLocations(f(row, "extra_locations"), decoder: decoder)).filter { !$0.isEmpty },
                aliases: f(row, "aliases")
            )
        }
    }

    /// `extra_locations` is a JSON list, or empty.
    private static func extraLocations(_ json: String, decoder: JSONDecoder) -> [String] {
        guard !json.isEmpty else { return [] }
        return (try? decoder.decode([String].self, from: Data(json.utf8))) ?? []
    }

    static func parseSecuritySecrets(_ csv: String) -> [SecuritySecretItem] {
        let rows = parseCSV(csv)
        guard let header = rows.first else { return [] }
        let index = Dictionary(uniqueKeysWithValues: header.enumerated().map { ($1, $0) })
        func f(_ row: [String], _ name: String) -> String {
            guard let i = index[name], i < row.count else { return "" }
            return row[i]
        }
        return rows.dropFirst().filter { $0.count > 1 }.map { row in
            SecuritySecretItem(
                repo: f(row, "repo"),
                visibility: f(row, "visibility"),
                rule: f(row, "rule"),
                file: f(row, "file"),
                line: Int(f(row, "line")) ?? 0,
                commit: f(row, "commit"),
                date: f(row, "date")
            )
        }
    }

    static func parseSupplyChainItems(_ csv: String) -> [SecuritySupplyChainItem] {
        let rows = parseCSV(csv)
        guard let header = rows.first else { return [] }
        let index = Dictionary(uniqueKeysWithValues: header.enumerated().map { ($1, $0) })
        func f(_ row: [String], _ name: String) -> String {
            guard let i = index[name], i < row.count else { return "" }
            return row[i]
        }
        return rows.dropFirst().filter { $0.count > 1 }.map { row in
            SecuritySupplyChainItem(
                target: f(row, "target"),
                category: f(row, "category"),
                severity: f(row, "severity"),
                location: f(row, "location"),
                detail: f(row, "detail")
            )
        }
    }

    static func parsePostureItems(_ csv: String) -> [SecurityPostureItem] {
        let rows = parseCSV(csv)
        guard let header = rows.first else { return [] }
        let index = Dictionary(uniqueKeysWithValues: header.enumerated().map { ($1, $0) })
        func f(_ row: [String], _ name: String) -> String {
            guard let i = index[name], i < row.count else { return "" }
            return row[i]
        }
        return rows.dropFirst().filter { $0.count > 1 }.map { row in
            SecurityPostureItem(
                category: f(row, "category"),
                severity: f(row, "severity"),
                subject: f(row, "subject"),
                detail: f(row, "detail")
            )
        }
    }

    /// Parses the `## Verdicts` markdown table in `Security.md`.
    static func parseVerdicts(_ markdown: String) -> [String: SecurityVerdict] {
        var inSection = false
        var headers: [String] = []
        var map: [String: SecurityVerdict] = [:]
        for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                if inSection { break }
                inSection = line.lowercased() == "## verdicts"
                continue
            }
            guard inSection, line.hasPrefix("|") else { continue }
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
            let cells = trimmed.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if headers.isEmpty {
                headers = cells.map { $0.lowercased() }
                continue
            }
            if cells.allSatisfy({ $0.allSatisfy { $0 == "-" || $0 == ":" || $0 == " " } }) {
                continue
            }
            guard cells.count >= 2 else { continue }
            let row = Dictionary(uniqueKeysWithValues: zip(headers, cells))
            let target = (row["target"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "` "))
            let verdict = (row["verdict"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "` ")).lowercased()
            let notes = headers.dropFirst(2).compactMap { row[$0] }.filter { !$0.isEmpty }.joined(separator: " · ")
            if !target.isEmpty {
                map[target] = SecurityVerdict(target: target, verdict: verdict, notes: notes,
                                              why: row["why"] ?? row["notes"] ?? "")
            }
        }
        return map
    }

    /// RFC 4180 CSV, as Python's `csv` module writes it: quoted fields, doubled quotes, CRLF.
    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = Array(text.unicodeScalars)[...]
        while let c = chars.popFirst() {
            if quoted {
                if c == "\"" {
                    if chars.first == "\"" { field.unicodeScalars.append(c); chars.removeFirst() } else { quoted = false }
                } else {
                    field.unicodeScalars.append(c)
                }
            } else if c == "\"" {
                quoted = true
            } else if c == "," {
                row.append(field); field = ""
            } else if c == "\n" || c == "\r" {
                if c == "\r", chars.first == "\n" { chars.removeFirst() }
                row.append(field); field = ""
                rows.append(row); row = []
            } else {
                field.unicodeScalars.append(c)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}
