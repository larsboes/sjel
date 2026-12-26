import Foundation
import os

extension AppInventoryScanner {
    // MARK: - Homebrew

    /// Risk of one outdated formula, from `security/autopilot.py brew-plan` (the rule's owner).
    struct BrewFormulaRisk: Sendable {
        let risk: UpdateRiskLevel
        let bump: String
        let reasons: [String]
    }

    static func parseBrewPlanJSON(_ data: Data) -> [String: BrewFormulaRisk] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [:] }
        return json.mapValues {
            BrewFormulaRisk(
                risk: UpdateRiskLevel(rawOrDefault: $0["risk"] as? String ?? "review"),
                bump: $0["bump"] as? String ?? "unknown",
                reasons: $0["reasons"] as? [String] ?? []
            )
        }
    }

    /// Passes the brew JSON this scan already has to `autopilot.py brew-plan` as files.
    static func loadBrewPlan(info: Data, outdated: Data) -> [String: BrewFormulaRisk] {
        guard let uv = findExecutable("uv") else { return [:] }
        let dir = FileManager.default.temporaryDirectory.appending(path: "sjel-brew-plan-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try info.write(to: dir.appending(path: "installed.json"))
            try outdated.write(to: dir.appending(path: "outdated.json"))
        } catch {
            return [:]
        }
        let res = runProcess(uv, arguments: [
            "run", "--directory", securityScript.path, "autopilot.py", "brew-plan",
            "--outdated", dir.appending(path: "outdated.json").path,
            "--installed", dir.appending(path: "installed.json").path,
        ])
        return res.exitCode == 0 ? parseBrewPlanJSON(res.stdout) : [:]
    }

    static func scanHomebrew(
        runningAppNames: Set<String> = [],
        pins: [UpdatePinItem] = [],
        keepItems: [KeepItemRecord] = [],
        shellCommandCounts: [String: Int] = [:]
    ) -> (packages: [BrewPackageItem], available: Bool) {
        guard let brewPath = findExecutable("brew") else {
            return ([], false)
        }
        let infoRes = runProcess(brewPath, arguments: ["info", "--json=v2", "--installed"])
        guard infoRes.exitCode == 0 else { return ([], true) }
        let outdatedRes = runProcess(brewPath, arguments: ["outdated", "--json=v2"])
        let outdatedMap = parseBrewOutdatedJSON(outdatedRes.stdout)
        let packages = parseBrewInfoJSON(
            infoRes.stdout,
            outdatedMap: outdatedMap,
            formulaRisk: loadBrewPlan(info: infoRes.stdout, outdated: outdatedRes.stdout),
            runningAppNames: runningAppNames,
            pins: pins,
            keepItems: keepItems,
            shellCommandCounts: shellCommandCounts
        )
        return (packages, true)
    }

    static func classifySemverBump(from current: String, to latest: String) -> String {
        func parse(_ s: String) -> (Int, Int, Int)? {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                .drop(while: { $0 == "v" || $0 == "V" })
            let core = trimmed.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == "+" || $0 == "," }).first.map(String.init) ?? ""
            let parts = core.split(separator: ".").compactMap { Int($0) }
            guard !parts.isEmpty else { return nil }
            return (parts[0], parts.count > 1 ? parts[1] : 0, parts.count > 2 ? parts[2] : 0)
        }
        guard let c = parse(current), let l = parse(latest) else { return "unknown" }
        if l.0 != c.0 { return l.0 > c.0 ? "major" : "patch" }
        if l.1 != c.1 { return c.0 == 0 ? "major" : (l.1 > c.1 ? "minor" : "patch") }
        return "patch"
    }

    static func parseBrewOutdatedJSON(_ data: Data) -> [String: String] {
        struct OutdatedRoot: Decodable {
            struct Formula: Decodable {
                let name: String
                let current_version: String?
            }
            struct Cask: Decodable {
                let name: String
                let current_version: String?
            }
            let formulae: [Formula]?
            let casks: [Cask]?
        }
        guard let root = try? JSONDecoder().decode(OutdatedRoot.self, from: data) else { return [:] }
        var map: [String: String] = [:]
        for f in root.formulae ?? [] {
            if let v = f.current_version { map["formula:\(f.name)"] = v }
        }
        for c in root.casks ?? [] {
            if let v = c.current_version { map["cask:\(c.name)"] = v }
        }
        return map
    }

    static func parseBrewInfoJSON(
        _ data: Data,
        outdatedMap: [String: String],
        formulaRisk: [String: BrewFormulaRisk] = [:],
        runningAppNames: Set<String> = [],
        pins: [UpdatePinItem] = [],
        keepItems: [KeepItemRecord] = [],
        shellCommandCounts: [String: Int] = [:]
    ) -> [BrewPackageItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let rawFormulae = root["formulae"] as? [[String: Any]] ?? []
        let rawCasks = root["casks"] as? [[String: Any]] ?? []
        let keptBrew = Set(keepItems.filter { $0.scope == "brew" }.map { $0.name.lowercased() })

        // Build reverse dependency map (formula -> installed formulae that depend on it)
        var reverseDeps: [String: [String]] = [:]
        for f in rawFormulae {
            guard let name = f["name"] as? String else { continue }
            let deps = f["dependencies"] as? [String] ?? []
            for dep in deps {
                reverseDeps[dep, default: []].append(name)
            }
        }

        func isPinned(_ name: String, latest: String?) -> Bool {
            guard let latest else { return false }
            return UpdatePinItem.active(in: pins, scope: "brew", package: name, version: latest) != nil
        }

        var items: [BrewPackageItem] = []

        for f in rawFormulae {
            guard let name = f["name"] as? String else { continue }
            let installedArr = f["installed"] as? [[String: Any]] ?? []
            let firstInstalled = installedArr.first
            let installedVer = (firstInstalled?["version"] as? String) ?? "—"
            let onRequest = firstInstalled?["installed_on_request"] as? Bool ?? true
            let asDep = firstInstalled?["installed_as_dependency"] as? Bool ?? false
            let latest = outdatedMap["formula:\(name)"]
            let usedBy = (reverseDeps[name] ?? []).sorted()
            let isDeprecated = f["deprecated"] as? Bool ?? false
            let homepage = f["homepage"] as? String
            let snoozed = isPinned(name, latest: latest)
            let historyHits = shellCommandCounts[name] ?? 0
            let isKept = keptBrew.contains(name.lowercased())

            var bump = "unknown"
            var risk: UpdateRiskLevel = .safe
            var reasons: [String] = []
            if latest != nil {
                if let plan = formulaRisk[name] {
                    (bump, risk, reasons) = (plan.bump, plan.risk, plan.reasons)
                } else {
                    risk = .review
                    reasons.append("Risk unknown: security/autopilot.py brew-plan did not run")
                }
            }
            if isDeprecated {
                reasons.append("Formula is deprecated upstream")
            }

            items.append(BrewPackageItem(
                id: "formula:\(name)",
                name: name,
                installedVersion: installedVer,
                latestVersion: latest,
                isOutdated: latest != nil,
                isCask: false,
                isDeprecated: isDeprecated,
                homepage: homepage,
                usedBy: usedBy,
                appBundleNames: [],
                isRunningApp: false,
                risk: risk,
                bump: bump,
                impactReasons: reasons,
                snoozed: snoozed,
                installedOnRequest: onRequest,
                installedAsDependency: asDep,
                shellHistoryCount: historyHits,
                kept: isKept
            ))
        }

        for c in rawCasks {
            guard let token = c["token"] as? String else { continue }
            let installedVer = (c["installed"] as? String) ?? (c["version"] as? String) ?? "—"
            let latest = outdatedMap["cask:\(token)"]
            let isDeprecated = c["deprecated"] as? Bool ?? false
            let homepage = c["homepage"] as? String
            let snoozed = isPinned(token, latest: latest)

            var appBundles: [String] = [], appPaths: [String] = []
            if let artifacts = c["artifacts"] as? [[String: Any]] {
                for art in artifacts {
                    if let apps = art["app"] as? [Any] {
                        // The resolved path, with `--appdir` and a renamed app applied.
                        if let target = art["target"] as? String, target.hasPrefix("/") { appPaths.append(target) }
                        for entry in apps {
                            if let s = entry as? String {
                                appBundles.append(URL(fileURLWithPath: s).lastPathComponent)
                            }
                        }
                    }
                }
            }

            let isRunning = appBundles.contains { bundle in
                let lower = bundle.lowercased()
                let stem = lower.replacingOccurrences(of: ".app", with: "")
                return runningAppNames.contains(lower) || runningAppNames.contains(stem)
            }

            var bump = "unknown"
            var risk: UpdateRiskLevel = .safe
            var reasons: [String] = []
            if let latest {
                bump = classifySemverBump(from: installedVer, to: latest)
                if bump == "major" {
                    risk = .breaking
                    reasons.append("Major app version jump")
                } else if isRunning {
                    risk = .review
                } else if bump == "patch" || bump == "minor" {
                    risk = .safe
                    reasons.append("Desktop app update (not currently running)")
                } else {
                    risk = .review
                    reasons.append("Check app release notes")
                }
                if isRunning {
                    let appLabel = appBundles.first?.replacingOccurrences(of: ".app", with: "") ?? token
                    reasons.append("\(appLabel) is currently running — upgrading will close/restart it")
                }
            }
            if isDeprecated {
                reasons.append("Cask is deprecated upstream")
            }

            items.append(BrewPackageItem(
                id: "cask:\(token)",
                name: token,
                installedVersion: installedVer,
                latestVersion: latest,
                isOutdated: latest != nil,
                isCask: true,
                isDeprecated: isDeprecated,
                homepage: homepage,
                usedBy: [],
                appBundleNames: appBundles,
                appPaths: appPaths,
                isRunningApp: isRunning,
                risk: risk,
                bump: bump,
                impactReasons: reasons,
                snoozed: snoozed,
                kept: keptBrew.contains(token.lowercased())
            ))
        }

        return items.sorted {
            if $0.isOutdated != $1.isOutdated { return $0.isOutdated && !$1.isOutdated }
            if $0.snoozed != $1.snoozed { return !$0.snoozed && $1.snoozed }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - Global Package Managers (uv tool, uv Python, npm, Bun, Cargo, Go, App Store, editor extensions)

    static func scanGlobalPackages() -> [GlobalPackageItem] {
        let scanners: [@Sendable () -> [GlobalPackageItem]] = [
            scanUVTools,
            scanGlobalNpm,
            scanGlobalBun,
            scanCargoBinaries,
            scanGoBinaries,
            scanUVPythons,
            scanAppStoreApps,
            scanEditorExtensions,
        ]
        let buckets = OSAllocatedUnfairLock(initialState: Array(repeating: [GlobalPackageItem](), count: scanners.count))
        DispatchQueue.concurrentPerform(iterations: scanners.count) { index in
            let found = scanners[index]()
            buckets.withLock { $0[index] = found }
        }
        return buckets.withLock { $0 }.flatMap { $0 }.sorted {
            if $0.manager.rawValue != $1.manager.rawValue { return $0.manager.rawValue < $1.manager.rawValue }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    static func parseUVToolList(_ output: String) -> [GlobalPackageItem] {
        var items: [GlobalPackageItem] = []
        for raw in output.split(separator: "\n") {
            let line = String(raw)
            // Tool lines start at column 0 (`ruff v0.8.4`), indented lines list executables (`- ruff`).
            guard !line.isEmpty, !line.hasPrefix(" "), !line.hasPrefix("-") else { continue }
            let parts = line.split(separator: " ")
            guard let name = parts.first else { continue }
            let version = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "v")) : "—"
            items.append(GlobalPackageItem(
                manager: .uvTool,
                name: String(name),
                installedVersion: version,
                latestVersion: nil,
                detail: "Python CLI via uv tool",
                path: ""
            ))
        }
        return items
    }

    private static func scanUVTools() -> [GlobalPackageItem] {
        guard let uv = findExecutable("uv") else { return [] }
        let res = runProcess(uv, arguments: ["tool", "list"])
        guard res.exitCode == 0 else { return [] }
        return parseUVToolList(res.stdoutText)
    }

    static func parseGlobalNpmJSON(_ data: Data) -> [GlobalPackageItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let deps = root["dependencies"] as? [String: [String: Any]] else {
            return []
        }
        return deps.keys.sorted().compactMap { name -> GlobalPackageItem? in
            if name == "npm" || name == "corepack" { return nil }
            let version = deps[name]?["version"] as? String ?? "—"
            return GlobalPackageItem(
                manager: .npmGlobal,
                name: name,
                installedVersion: version,
                latestVersion: nil,
                detail: "Global npm package",
                path: ""
            )
        }
    }

    private static func scanGlobalNpm() -> [GlobalPackageItem] {
        guard let npm = findExecutable("npm") else { return [] }
        let res = runProcess(npm, arguments: ["list", "-g", "--depth=0", "--json"])
        guard !res.stdout.isEmpty else { return [] }
        return parseGlobalNpmJSON(res.stdout)
    }

    static func parseGlobalBunPackageJSON(_ data: Data) -> [GlobalPackageItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let deps = root["dependencies"] as? [String: String] else {
            return []
        }
        return deps.keys.sorted().map { name in
            let ver = (deps[name] ?? "—").trimmingCharacters(in: CharacterSet(charactersIn: "^~"))
            return GlobalPackageItem(
                manager: .bunGlobal,
                name: name,
                installedVersion: ver,
                latestVersion: nil,
                detail: "Global Bun package",
                path: ""
            )
        }
    }

    private static func scanGlobalBun() -> [GlobalPackageItem] {
        let pkgURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".bun/install/global/package.json")
        guard let data = try? Data(contentsOf: pkgURL) else { return [] }
        return parseGlobalBunPackageJSON(data)
    }

    private static func scanCargoBinaries() -> [GlobalPackageItem] {
        let binDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cargo/bin")
        let coreTools: Set<String> = ["cargo", "rustc", "rustup", "rustdoc", "rustfmt", "cargo-fmt", "cargo-clippy", "clippy-driver", "rust-gdb", "rust-lldb", "rust-analyzer", "rls", "cargo-miri"]
        guard let entries = try? FileManager.default.contentsOfDirectory(at: binDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        return entries.compactMap { url -> GlobalPackageItem? in
            let name = url.lastPathComponent
            if coreTools.contains(name) { return nil }
            return GlobalPackageItem(
                manager: .cargo,
                name: name,
                installedVersion: "installed",
                latestVersion: nil,
                detail: "~/.cargo/bin",
                path: url.path
            )
        }
    }

    private static func scanGoBinaries() -> [GlobalPackageItem] {
        let binDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("go/bin")
        guard let entries = try? FileManager.default.contentsOfDirectory(at: binDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        let files = entries.filter { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
        guard !files.isEmpty else { return [] }
        let goPath = findExecutable("go")
        let results = OSAllocatedUnfairLock(initialState: Array<GlobalPackageItem?>(repeating: nil, count: files.count))
        DispatchQueue.concurrentPerform(iterations: files.count) { index in
            let url = files[index]
            var goVer = "Go binary"
            if let goPath {
                let res = runProcess(goPath, arguments: ["version", url.path])
                if res.exitCode == 0 {
                    let parts = res.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
                    if let gv = parts.last { goVer = "built with \(gv)" }
                }
            }
            let item = GlobalPackageItem(
                manager: .goBin,
                name: url.lastPathComponent,
                installedVersion: goVer.replacingOccurrences(of: "built with ", with: ""),
                latestVersion: nil,
                detail: "~/go/bin · \(goVer)",
                path: url.path
            )
            results.withLock { $0[index] = item }
        }
        return results.withLock { $0 }.compactMap { $0 }
    }

    /// `uv python list --only-installed --output-format json`, kept to interpreters under `uv python dir`.
    /// Homebrew and system Pythons appear in that list too but belong to other owners.
    static func parseUVPythonList(_ data: Data, managedDir: String) -> [GlobalPackageItem] {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], !managedDir.isEmpty else { return [] }
        var seen = Set<String>()
        return rows.compactMap { row -> GlobalPackageItem? in
            guard let key = row["key"] as? String, let path = row["path"] as? String,
                  path.hasPrefix(managedDir + "/"), seen.insert(key).inserted else { return nil }
            return GlobalPackageItem(
                manager: .uvPython,
                name: key,
                installedVersion: row["version"] as? String ?? "—",
                latestVersion: nil,
                detail: "Python interpreter managed by uv",
                path: path
            )
        }
    }

    private static func scanUVPythons() -> [GlobalPackageItem] {
        guard let uv = findExecutable("uv") else { return [] }
        let dir = runProcess(uv, arguments: ["python", "dir"])
        let list = runProcess(uv, arguments: ["python", "list", "--only-installed", "--output-format", "json"])
        guard dir.exitCode == 0, list.exitCode == 0 else { return [] }
        return parseUVPythonList(list.stdout, managedDir: dir.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `mas list --json` prints one JSON object per line.
    static func parseMasList(_ output: String, outdated: [String: String]) -> [GlobalPackageItem] {
        output.split(separator: "\n").compactMap { line -> GlobalPackageItem? in
            guard let data = line.data(using: .utf8),
                  let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let adamID = row["adamID"] as? Int, let name = row["name"] as? String else { return nil }
            return GlobalPackageItem(
                manager: .appStore,
                name: name,
                installedVersion: row["version"] as? String ?? "—",
                latestVersion: outdated[String(adamID)],
                detail: row["bundleID"] as? String ?? "Mac App Store",
                path: row["path"] as? String ?? ""
            )
        }
    }

    /// `mas outdated` text lines: `497799835  Xcode  (15.0 -> 15.1)`. Returns adamID → new version.
    static func parseMasOutdated(_ output: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in output.split(separator: "\n") {
            guard let m = line.firstMatch(of: /^\s*(\d+)\s.*\(.*->\s*([^)\s]+)\s*\)\s*$/) else { continue }
            result[String(m.1)] = String(m.2)
        }
        return result
    }

    private static func scanAppStoreApps() -> [GlobalPackageItem] {
        guard let mas = findExecutable("mas") else { return [] }
        let list = runProcess(mas, arguments: ["list", "--json"])
        guard list.exitCode == 0 else { return [] }
        let outdated = runProcess(mas, arguments: ["outdated"])
        return parseMasList(list.stdoutText, outdated: outdated.exitCode == 0 ? parseMasOutdated(outdated.stdoutText) : [:])
    }

    /// Zed `extension.toml`: top-level `name = "…"` and `version = "…"` lines.
    static func parseZedExtensionTOML(_ text: String, id: String, path: String) -> GlobalPackageItem {
        func value(_ key: String) -> String? {
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1)
                guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == key else { continue }
                return parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
            return nil
        }
        return GlobalPackageItem(
            manager: .zedExtension, name: value("name") ?? id, installedVersion: value("version") ?? "—",
            latestVersion: nil, detail: "Zed extension · \(id)", path: path
        )
    }

    /// VS Code and Cursor `extensions/extensions.json`.
    static func parseVSCodeExtensionsJSON(_ data: Data, manager: GlobalPackageManager) -> [GlobalPackageItem] {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return rows.compactMap { row -> GlobalPackageItem? in
            guard let id = (row["identifier"] as? [String: Any])?["id"] as? String else { return nil }
            return GlobalPackageItem(
                manager: manager, name: id, installedVersion: row["version"] as? String ?? "—", latestVersion: nil,
                detail: "\(manager.rawValue) extension", path: (row["location"] as? [String: Any])?["path"] as? String ?? ""
            )
        }
    }

    /// Obsidian community plugin `manifest.json`; `enabled` comes from `.obsidian/community-plugins.json`.
    static func parseObsidianPluginManifest(_ data: Data, enabled: Bool, path: String) -> GlobalPackageItem? {
        guard let row = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = row["id"] as? String else { return nil }
        return GlobalPackageItem(
            manager: .obsidianPlugin, name: row["name"] as? String ?? id, installedVersion: row["version"] as? String ?? "—",
            latestVersion: nil, detail: "Obsidian plugin · \(enabled ? "enabled" : "disabled") in the main vault", path: path
        )
    }

    private static func scanEditorExtensions() -> [GlobalPackageItem] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        func subdirectories(_ url: URL) -> [URL] {
            // Not `.skipsHiddenFiles`: it returns nothing for a folder inside a hidden one, such as `.obsidian/plugins`.
            ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []).filter { !$0.lastPathComponent.hasPrefix(".") }
        }
        var items: [GlobalPackageItem] = []

        let zed = home.appending(path: "Library/Application Support/Zed/extensions/installed")
        for dir in subdirectories(zed) {
            guard let text = try? String(contentsOf: dir.appending(path: "extension.toml"), encoding: .utf8) else { continue }
            items.append(parseZedExtensionTOML(text, id: dir.lastPathComponent, path: dir.path))
        }

        for (folder, manager) in [(".vscode", GlobalPackageManager.vscodeExtension), (".cursor", .cursorExtension)] {
            if let data = try? Data(contentsOf: home.appending(path: "\(folder)/extensions/extensions.json")) {
                items.append(contentsOf: parseVSCodeExtensionsJSON(data, manager: manager))
            }
        }

        let obsidian = SjelPaths.vault.appending(path: ".obsidian")
        let enabledIDs = (try? Data(contentsOf: obsidian.appending(path: "community-plugins.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String] }
            .map(Set.init) ?? []
        for dir in subdirectories(obsidian.appending(path: "plugins")) {
            guard let data = try? Data(contentsOf: dir.appending(path: "manifest.json")) else { continue }
            if let item = parseObsidianPluginManifest(data, enabled: enabledIDs.contains(dir.lastPathComponent), path: dir.path) {
                items.append(item)
            }
        }
        return items
    }
}
