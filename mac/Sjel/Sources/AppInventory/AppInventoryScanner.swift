import AppKit
import CoreServices
import Foundation
import Security

enum AppInventoryScanner {
    static let updatePinsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/state/sjel/security/update-pins.json")
    static let keepItemsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/state/sjel/security/keep-items.json")
    static let radarMarkdownURL = securityFolder.appending(path: "Tooling-Radar.md")

    static func loadUpdatePins(url: URL = updatePinsURL) -> [UpdatePinItem] {
        guard let data = try? Data(contentsOf: url),
              let pins = try? JSONDecoder().decode([UpdatePinItem].self, from: data) else {
            return []
        }
        return pins
    }

    static func loadKeepItems(url: URL = keepItemsURL) -> [KeepItemRecord] {
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([KeepItemRecord].self, from: data) else {
            return []
        }
        return items
    }

    /// Read command token frequencies from `~/.zsh_history` without ever retaining command arguments.
    static func readShellCommandCounts(historyURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".zsh_history")) -> [String: Int] {
        guard let data = try? Data(contentsOf: historyURL),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return [:]
        }
        var counts: [String: Int] = [:]
        for rawLine in text.split(separator: "\n") {
            var line = rawLine
            if line.hasPrefix(": "), let semi = line.firstIndex(of: ";") {
                line = line[line.index(after: semi)...]
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            var parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard !parts.isEmpty else { continue }
            if parts[0] == "sudo" || parts[0] == "env", parts.count > 1 {
                parts.removeFirst()
            }
            let cmd = URL(fileURLWithPath: String(parts[0])).lastPathComponent
            if !cmd.isEmpty {
                counts[cmd, default: 0] += 1
            }
        }
        return counts
    }

    static func loadToolingRadar(url: URL = radarMarkdownURL) -> [ToolingRadarItem] {
        guard let markdown = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parseToolingRadar(markdown)
    }

    static func parseToolingRadar(_ markdown: String) -> [ToolingRadarItem] {
        var headers: [String] = []
        var items: [ToolingRadarItem] = []
        for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("|") else {
                if !headers.isEmpty { break }
                continue
            }
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
            let cells = trimmed.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if headers.isEmpty {
                let lower = cells.map { $0.lowercased() }
                if lower.first == "tool" {
                    headers = lower
                }
                continue
            }
            if cells.allSatisfy({ $0.allSatisfy { $0 == "-" || $0 == ":" || $0 == " " } }) {
                continue
            }
            guard !cells.isEmpty else { continue }
            let row = Dictionary(uniqueKeysWithValues: zip(headers, cells))
            let tool = (row["tool"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "` "))
            guard !tool.isEmpty else { continue }
            items.append(ToolingRadarItem(
                tool: tool,
                category: row["category"] ?? "CLI",
                status: (row["status"] ?? "watching").lowercased(),
                replaces: row["replaces"] ?? "",
                brew: row["brew"] ?? "",
                url: row["url"] ?? "",
                notes: row["notes"] ?? ""
            ))
        }
        return items
    }

    static func loadFeedTriageRadarItems(limit: Int = 12) -> [FeedTriageRadarItem] {
        let script = SjelPaths.repoRoot.appending(path: "feed-triage/feed-triage")
        guard FileManager.default.isExecutableFile(atPath: script.path) else { return [] }
        let interests = SjelPaths.vault.appending(path: "Resources/Interests.md")
        var args = ["preview", "--limit", String(limit), "--json"]
        if FileManager.default.fileExists(atPath: interests.path) {
            args += ["--interests", interests.path]
        }
        let res = runProcess(script.path, arguments: args)
        guard res.exitCode == 0 else { return [] }
        return parseFeedTriageJSON(res.stdout)
    }

    /// Reads `feed-triage preview --json`: a top-level array of items with `link` (feed_triage.py, cmd_preview).
    static func parseFeedTriageJSON(_ data: Data) -> [FeedTriageRadarItem] {
        guard let rawItems = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return rawItems.compactMap { item -> FeedTriageRadarItem? in
            guard let id = item["id"] as? String, !id.isEmpty,
                  let title = item["title"] as? String, !title.isEmpty else {
                return nil
            }
            return FeedTriageRadarItem(
                id: id,
                title: title,
                url: item["link"] as? String ?? "",
                feed: item["feed"] as? String ?? "",
                published: item["published"] as? String ?? "",
                score: item["score"] as? Double ?? 0,
                whyMatched: item["why_matched"] as? [String] ?? []
            )
        }
    }

    /// The installed software. The findings load on their own (`loadSecurityScan`), because this takes longer.
    static func scanSystem() async -> AppInventorySnapshot {
        let runningApps = Set(
            NSWorkspace.shared.runningApplications.compactMap { app -> [String]? in
                var names: [String] = []
                if let url = app.bundleURL {
                    names.append(url.lastPathComponent.lowercased())
                }
                if let localized = app.localizedName {
                    names.append(localized.lowercased())
                }
                return names
            }.flatMap { $0 }
        )
        let pins = loadUpdatePins()
        let keepItems = loadKeepItems()
        let shellCounts = await Task.detached(priority: .utility) { readShellCommandCounts() }.value
        async let apps = Task.detached(priority: .utility) { scanApplications(keepItems: keepItems) }.value
        async let brew = Task.detached(priority: .utility) {
            scanHomebrew(runningAppNames: runningApps, pins: pins, keepItems: keepItems, shellCommandCounts: shellCounts)
        }.value
        async let globals = Task.detached(priority: .utility) { scanGlobalPackages() }.value
        async let radar = Task.detached(priority: .utility) { loadToolingRadar() }.value
        async let feedItems = Task.detached(priority: .utility) { loadFeedTriageRadarItems() }.value

        let (appList, brewResult, globalList, radarList, feedList) = await (apps, brew, globals, radar, feedItems)
        let agentList = await Task.detached(priority: .utility) {
            scanLaunchAgents(apps: appList, keepItems: keepItems)
        }.value

        return AppInventorySnapshot(
            apps: appList,
            brewPackages: brewResult.packages,
            globalPackages: globalList,
            launchAgents: agentList,
            brewAvailable: brewResult.available,
            updatePins: pins,
            keepItems: keepItems,
            radarItems: radarList,
            feedTriageItems: feedList,
            scannedAt: Date()
        )
    }

    // MARK: - Applications

    static func appLastUsedDate(at url: URL) -> Date? {
        guard let mdItem = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL),
              let raw = MDItemCopyAttribute(mdItem, kMDItemLastUsedDate) else {
            return nil
        }
        return raw as? Date
    }

    static func scanApplications(
        roots: [URL] = [
            URL(fileURLWithPath: "/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ],
        keepItems: [KeepItemRecord] = []
    ) -> [InstalledAppItem] {
        let fm = FileManager.default
        let homeApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        let keptAppNames = Set(keepItems.filter { $0.scope == "app" }.map { $0.name.lowercased() })
        var results: [InstalledAppItem] = []

        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }

            for url in entries where url.pathExtension == "app" {
                let plistURL = url.appendingPathComponent("Contents/Info.plist")
                guard let data = try? Data(contentsOf: plistURL),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                    continue
                }
                let name = (plist["CFBundleDisplayName"] as? String)
                    ?? (plist["CFBundleName"] as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let bundleID = (plist["CFBundleIdentifier"] as? String) ?? "unknown"
                let shortVer = (plist["CFBundleShortVersionString"] as? String) ?? ""
                let buildVer = (plist["CFBundleVersion"] as? String) ?? ""
                let version = shortVer.isEmpty ? buildVer : (buildVer.isEmpty || buildVer == shortVer ? shortVer : "\(shortVer) (\(buildVer))")
                let sig = inspectCodeSignature(appURL: url)
                let lastUsed = appLastUsedDate(at: url)
                let usage = AppUsageStatus.from(lastUsed: lastUsed)
                let isKept = keptAppNames.contains(name.lowercased()) || keptAppNames.contains(bundleID.lowercased())
                results.append(InstalledAppItem(
                    id: url.path,
                    name: name,
                    bundleID: bundleID,
                    version: version.isEmpty ? "—" : version,
                    path: url.path,
                    signature: sig,
                    isUserApp: url.path.hasPrefix(homeApps),
                    lastUsedDate: lastUsed,
                    usageStatus: usage,
                    kept: isKept
                ))
            }
        }
        let countsByBundle = Dictionary(grouping: results.filter { $0.bundleID != "unknown" }, by: \.bundleID).mapValues(\.count)
        for i in results.indices {
            if (countsByBundle[results[i].bundleID] ?? 0) > 1 {
                results[i].isDuplicateInstall = true
            }
        }
        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func inspectCodeSignature(appURL: URL) -> InstalledAppItem.SignatureKind {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else {
            return .unsigned
        }
        var infoCF: CFDictionary?
        let status = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoCF
        )
        guard status == errSecSuccess, let info = infoCF as? [String: Any] else {
            return .unsigned
        }
        if info[kSecCodeInfoIdentifier as String] == nil {
            return .unsigned
        }
        if let flags = info[kSecCodeInfoFlags as String] as? UInt32,
           (flags & SecCodeSignatureFlags.adhoc.rawValue) != 0 {
            return .adHoc
        }
        if let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate], !certs.isEmpty {
            for cert in certs {
                var nameCF: CFString?
                if SecCertificateCopyCommonName(cert, &nameCF) == errSecSuccess,
                   let name = nameCF as String? {
                    if name == "Software Signing" || name == "Apple Code Signing" || name.hasPrefix("Apple ") && name.contains("Code Signing") {
                        return .apple
                    }
                    if name.hasPrefix("Developer ID Application:") {
                        return .developerID
                    }
                    if name.hasPrefix("Apple Development:") {
                        return .development
                    }
                }
            }
            return .developerID
        }
        return .adHoc
    }

    // MARK: - Launch Agents

    static func scanLaunchAgents(
        apps: [InstalledAppItem] = [],
        keepItems: [KeepItemRecord] = []
    ) -> [LaunchAgentItem] {
        let fm = FileManager.default
        let userAgents = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        let systemAgents = URL(fileURLWithPath: "/Library/LaunchAgents")
        let keptAgents = Set(keepItems.filter { $0.scope == "agent" }.map { $0.name.lowercased() })
        let unusedApps = apps.filter { $0.usageStatus == .unused && !$0.kept && $0.signature != .apple }
        var items: [LaunchAgentItem] = []

        for (dir, scope) in [(userAgents, "User"), (systemAgents, "System")] {
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }
            for file in files where file.pathExtension == "plist" {
                var label = file.deletingPathExtension().lastPathComponent
                var execPath = ""
                if let data = try? Data(contentsOf: file),
                   let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                    if let parsedLabel = plist["Label"] as? String {
                        label = parsedLabel
                    }
                    if let prog = plist["Program"] as? String {
                        execPath = prog
                    } else if let progArgs = plist["ProgramArguments"] as? [String], let first = progArgs.first {
                        execPath = first
                    }
                }
                let missing = !execPath.isEmpty && execPath.hasPrefix("/") && !fm.fileExists(atPath: execPath)
                let unusedApp = unusedApps.first { app in
                    !execPath.isEmpty && execPath.hasPrefix(app.path)
                }?.name
                items.append(LaunchAgentItem(
                    id: file.path,
                    label: label,
                    path: file.path,
                    scope: scope,
                    executablePath: execPath,
                    targetMissing: missing,
                    unusedAppName: unusedApp,
                    kept: keptAgents.contains(label.lowercased())
                ))
            }
        }
        return items.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }

    // MARK: - Helpers

    static func findExecutable(_ name: String) -> String? {
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            let candidate = "\(dir)/\(name)"
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    static func runProcess(_ path: String, arguments: [String]) -> Subprocess.Output {
        do {
            return try Subprocess.run(path, arguments: arguments)
        } catch {
            return Subprocess.Output(exitCode: -1, stdout: Data(), stderr: Data(error.localizedDescription.utf8))
        }
    }
}
