import Darwin
import Foundation
import os

enum StorageKind: String, Sendable, Decodable {
    case rebuildable = "Rebuildable"
    case application = "Installed app"
    case appData = "App data"
    case personal = "Personal data"
    case retained = "Retained copies & state"
    case system = "macOS-managed"
    case trash = "In Trash"
    case leftover = "Left by a removed tool"
    case ignored = "Ignored by git"
}

/// Where a tool keeps data, and how to tell that the tool is still installed.
/// `programs` are names searched in `StorageScanner.programFolders` or paths under the home folder;
/// `apps` are bundle names searched in the scanned Applications folders.
struct ToolFootprint: Sendable {
    let tool: String
    var programs: [String] = []
    var apps: [String] = []
    let data: [String]

    /// Tools that agents and editors install. Add a row when you remove a tool that leaves data.
    /// Do not list a folder that a kept tool shares (Antigravity uses ~/.gemini).
    static let known: [ToolFootprint] = [
        .init(tool: "Codex CLI", programs: ["codex"], data: [".codex"]),
        .init(tool: "OpenCode", programs: ["opencode", ".opencode/bin/opencode"],
              data: [".opencode", ".config/opencode", ".local/share/opencode", ".local/state/opencode", ".cache/opencode"]),
        .init(tool: "GitHub Copilot CLI", programs: ["copilot"], data: [".copilot", "Library/Caches/copilot"]),
        .init(tool: "Kiro", programs: ["kiro-cli", "kiro"], apps: ["Kiro.app"],
              data: [".kiro", "Library/Application Support/kiro-cli", "Library/Application Support/Kiro"]),
        .init(tool: "Cursor", programs: ["cursor"], apps: ["Cursor.app"],
              data: [".cursor", "Library/Application Support/Cursor"]),
        .init(tool: "Windsurf", programs: ["windsurf"], apps: ["Windsurf.app"],
              data: [".windsurf", ".codeium", "Library/Application Support/Windsurf"]),
        .init(tool: "Visual Studio Code", programs: ["code"], apps: ["Visual Studio Code.app"],
              data: [".vscode", "Library/Application Support/Code"]),
        .init(tool: "Ollama", programs: ["ollama"], apps: ["Ollama.app"], data: [".ollama", "Library/Caches/ollama"]),
        .init(tool: "oMLX", programs: ["omlx"], apps: ["oMLX.app"], data: [".omlx"]),
    ]
}

enum StorageHandoff: Sendable {
    case application(title: String, bundleID: String)
    case documentation(URL)

    static let orbStack = Self.application(title: "Open OrbStack", bundleID: "dev.kdrag0n.MacVirt")
    static let xcode = Self.application(title: "Open Xcode", bundleID: "com.apple.dt.Xcode")
    static let settings = Self.application(title: "Open System Settings", bundleID: "com.apple.systempreferences")
}

struct StorageLocation: Sendable {
    let name: String
    let owner: String
    let kind: StorageKind
    let url: URL
    let guidance: String
    var handoff: StorageHandoff? = nil
    /// Smaller measured items are left out of the report.
    var minimumBytes: Int64 = 0
}

struct StorageLocationItem: Identifiable, Sendable {
    let location: StorageLocation
    let bytes: Int64?
    let gaps: Int
    let firstGap: String?
    /// A folder that the map can open. An app or a photo library is one thing, so it is not one.
    var isFolder = false

    var id: String { location.url.path }
}

/// What lies directly in one folder of the report.
struct StorageLevel: Sendable {
    /// Nil for the small items that the map puts into one tile.
    let folder: StorageLocationItem?
    let title: String
    /// Largest first.
    let items: [StorageLocationItem]
    /// What the sizes leave out.
    var notes: [String] = []
}

struct StorageReport: Sendable {
    let items: [StorageLocationItem]
    let discoveryGaps: [String]
    let volumeCapacity: Int64?
    let volumeFree: Int64?
    /// Space that macOS can free by itself, such as local copies of iCloud files. It is not in `volumeFree`.
    var volumePurgeable: Int64?
    var changes: StorageChanges?
    var configuredPaths: [String] = []
    var configurationError: String?

    var measuredBytes: Int64 { items.compactMap(\.bytes).reduce(0, +) }
    var gaps: Int { discoveryGaps.count + items.map(\.gaps).reduce(0, +) }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

enum StorageScanner {
    /// Metadata only. Never reads file contents, fetches cloud files, or performs cleanup.
    static func scan(configuration: URL) async -> StorageReport {
        await Task.detached(priority: .utility) {
            var report = scanOnDisk(home: FileManager.default.homeDirectoryForCurrentUser, configuration: configuration)
            report.changes = StorageHistory().baseline().map { StorageChanges(from: $0, to: report) }
            return report
        }.value
    }

    /// Folders that hold installed command-line programs. Paths starting with "~/" are under the home folder.
    static let programFolders = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "~/.local/bin",
                                 "~/.bun/bin", "~/.cargo/bin", "~/.npm-global/bin", "~/go/bin"]

    /// Folders under the home folder searched for git repositories, and how many levels down.
    static let repositoryRoots = ["Developer"]
    static let repositoryDepth = 3
    /// Ignored folders smaller than this are left out: most repositories have many small caches.
    static let ignoredMinimumBytes: Int64 = 256 * 1024 * 1024

    private struct ConfiguredLocation: Decodable {
        let path, name, owner, guidance: String
        let kind: StorageKind
    }

    /// Only add measurement roots. The cleanup command never consumes this list.
    private static func configuredLocations(_ file: URL, home: URL) throws -> [StorageLocation] {
        let rows = try JSONDecoder().decode([ConfiguredLocation].self, from: Data(contentsOf: file))
        var paths = Set<String>()
        return try rows.map { row in
            let parts = row.path.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0 == "~" }),
                  !row.path.contains("\0"), paths.insert(row.path).inserted,
                  !row.name.isEmpty, !row.owner.isEmpty, !row.guidance.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var url = home
            for part in parts {
                url.append(component: String(part), directoryHint: .notDirectory)
                if case .success(let info) = metadata(url), fileType(info) == S_IFLNK {
                    throw CocoaError(.fileReadInvalidFileName)
                }
            }
            return StorageLocation(name: row.name, owner: row.owner, kind: row.kind, url: url, guidance: row.guidance)
        }
    }

    // MARK: - Inside a folder

    /// Names of folders that hold secrets. Sjel does not measure or list them when it opens the folder around them.
    static let privateNames: Set<String> = [
        ".ssh", ".gnupg", ".aws", ".kube", ".azure", ".docker", ".password-store", ".secrets",
        "keychains", "secrets", "credentials", "_credentials", "confidential",
    ]

    static func isPrivate(_ url: URL) -> Bool { privateNames.contains(url.lastPathComponent.lowercased()) }

    /// Measures what lies directly in `folder`, off the main thread. Nil when the task is cancelled.
    static func children(of folder: StorageLocationItem, in report: StorageReport) async -> StorageLevel? {
        let others = report.items.map(\.location.url)
        let work = Task.detached(priority: .userInitiated) { childrenOnDisk(of: folder, excluding: others) }
        let level = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        return Task.isCancelled ? nil : level
    }

    /// Metadata only, like the scan. Links, other volumes and private folders are not entered.
    /// `others` are the locations with their own row. The report counts them there, so they are left out here.
    static func childrenOnDisk(of folder: StorageLocationItem, excluding others: [URL]) -> StorageLevel {
        let parent = folder.location
        func level(_ items: [StorageLocationItem], _ notes: [String]) -> StorageLevel {
            StorageLevel(folder: folder, title: parent.name, items: items, notes: notes)
        }
        guard !isPrivate(parent.url) else { return level([], ["Sjel does not open private folders."]) }
        guard case .success(let info) = metadata(parent.url), fileType(info) == S_IFDIR else {
            return level([], ["This is no longer a folder. Scan again."])
        }
        guard !isOnlyInCloud(info) else { return level([], ["This folder is only in the cloud."]) }
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(at: parent.url, includingPropertiesForKeys: nil)
        } catch {
            return level([], ["Cannot read this folder: \(error.localizedDescription)"])
        }
        let own = Set(others.compactMap { try? metadata($0).get() }.map(FileID.init))
        var locations: [StorageLocation] = []
        var privateCount = 0, volumeCount = 0, ownCount = 0
        for entry in entries {
            guard case .success(let child) = metadata(entry), [S_IFREG, S_IFDIR].contains(fileType(child)) else { continue }
            if own.contains(FileID(child)) { ownCount += 1; continue }
            if fileType(child) == S_IFDIR, isPrivate(entry) { privateCount += 1; continue }
            if child.st_dev != info.st_dev { volumeCount += 1; continue }
            locations.append(StorageLocation(name: entry.lastPathComponent, owner: parent.owner, kind: parent.kind, url: entry,
                                             guidance: "Part of \(parent.name). \(parent.guidance)", handoff: parent.handoff))
        }
        let items = measure(locations, excluding: others)
        let unmeasured = items.count { $0.bytes == nil }, gaps = items.map(\.gaps).reduce(0, +)
        return level(items, [
            ownCount > 0 ? "\(ownCount) with \(ownCount == 1 ? "its" : "their") own place in the overview" : nil,
            privateCount > 0 ? "\(privateCount) private, not measured" : nil,
            volumeCount > 0 ? "\(volumeCount) on another volume" : nil,
            unmeasured > 0 ? "\(unmeasured) not readable" : nil,
            gaps > unmeasured ? "Partly measured: \(gaps - unmeasured) places inside were not readable" : nil,
        ].compactMap { $0 })
    }

    static func scanOnDisk(
        home: URL,
        configuration: URL? = nil,
        applications: URL = URL(fileURLWithPath: "/Applications"),
        simulatorAssets: URL = URL(fileURLWithPath: "/System/Volumes/Data/System/Library/AssetsV2/com_apple_MobileAsset_iOSSimulatorRuntime"),
        systemLocations: [StorageLocation] = systemLocations,
        footprints: [ToolFootprint] = ToolFootprint.known,
        programFolders: [String] = programFolders
    ) -> StorageReport {
        var locations = knownLocations(home: home, simulatorAssets: simulatorAssets) + systemLocations
        var discoveryGaps: [String] = []
        var extra: [StorageLocation] = []
        var configurationError: String?
        if let configuration {
            do {
                extra = try configuredLocations(configuration, home: home)
                locations += extra
            } catch {
                let message = "Cannot load storage locations from \(configuration.path): \(error)"
                discoveryGaps.append(message)
                configurationError = message
            }
        }
        let appRoots = [applications, home.appending(path: "Applications", directoryHint: .isDirectory)]
        for root in appRoots {
            collectApplications(in: root, locations: &locations, gaps: &discoveryGaps)
        }
        locations += leftovers(home: home, appRoots: appRoots, footprints: footprints, programFolders: programFolders)
        locations += ignoredInRepositories(
            repositoryRoots.map { home.appending(path: $0, directoryHint: .isDirectory) }, gaps: &discoveryGaps)
        let capacity = try? FileManager.default.attributesOfFileSystem(forPath: home.path)
        let free = (capacity?[.systemFreeSize] as? NSNumber)?.int64Value
        let withPurgeable = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        return StorageReport(
            items: measure(locations),
            discoveryGaps: discoveryGaps,
            volumeCapacity: (capacity?[.systemSize] as? NSNumber)?.int64Value,
            volumeFree: free,
            volumePurgeable: free.flatMap { free in withPurgeable.map { max(0, $0 - free) } },
            configuredPaths: extra.map(\.url.path).sorted(), configurationError: configurationError
        )
    }

    /// Locations outside the home folder. A more specific location above is not counted here again.
    static var systemLocations: [StorageLocation] {
        var locations = [
            StorageLocation(name: "Homebrew packages", owner: "Homebrew", kind: .application, url: URL(filePath: "/opt/homebrew"),
                            guidance: "List packages that you no longer need with brew leaves, and preview brew autoremove --dry-run."),
            StorageLocation(name: "Temporary files", owner: "Various programs", kind: .appData, url: URL(filePath: "/private/tmp"),
                            guidance: "macOS empties this folder at a restart. Check that no running program uses a file before you remove it."),
            StorageLocation(name: "Downloaded macOS assets", owner: "macOS", kind: .system,
                            url: URL(filePath: "/System/Volumes/Data/System/Library/AssetsV2"),
                            guidance: "Models, voices and fonts that macOS manages. Do not delete them by hand.", handoff: .settings),
        ]
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        if confstr(_CS_DARWIN_USER_CACHE_DIR, &path, path.count) > 0 {
            let caches = URL(filePath: String(decoding: path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self),
                             directoryHint: .isDirectory)
            locations.append(StorageLocation(name: "Clang module cache", owner: "Xcode", kind: .rebuildable, url: caches.appending(path: "clang"),
                                             guidance: "Quit active builds before removing it. The next build creates it again."))
            locations.append(StorageLocation(name: "System caches of this user", owner: "macOS", kind: .system, url: caches.deletingLastPathComponent(),
                                             guidance: "macOS and running apps use these files. A restart clears a part of them."))
        }
        return locations
    }

    private static func knownLocations(home: URL, simulatorAssets: URL) -> [StorageLocation] {
        func location(
            _ name: String, _ owner: String, _ kind: StorageKind, _ path: String,
            _ guidance: String, _ handoff: StorageHandoff? = nil
        ) -> StorageLocation {
            StorageLocation(name: name, owner: owner, kind: kind, url: home.appending(path: path),
                            guidance: guidance, handoff: handoff)
        }
        func docs(_ url: URL) -> StorageHandoff { .documentation(url) }
        return [
            location("OrbStack virtual disk", "OrbStack", .appData,
                     "Library/Group Containers/HUAQ24HBR6.dev.orbstack/data/data.img.raw",
                     "Review Linux machines and Docker images, volumes and build cache in OrbStack. Never delete the backing disk to reclaim individual items.", .orbStack),
            location("DerivedData", "Xcode", .rebuildable, "Library/Developer/Xcode/DerivedData",
                     "Quit active builds before removing generated data. It is rebuilt next time.", .xcode),
            location("Archives", "Xcode", .retained, "Library/Developer/Xcode/Archives",
                     "Review in Window → Organizer → Archives. Keep shipped builds and their symbols if you may need to debug them.", .xcode),
            location("iOS DeviceSupport", "Xcode", .rebuildable, "Library/Developer/Xcode/iOS DeviceSupport",
                     "Review per device and OS. Keep support files for devices you currently debug.", .xcode),
            location("Simulator devices", "Xcode", .appData, "Library/Developer/CoreSimulator/Devices",
                     "Review in Window → Devices and Simulators. Removing a device also removes its local test data.", .xcode),
            location("Simulator caches", "Xcode", .rebuildable, "Library/Developer/CoreSimulator/Caches",
                     "Leave alone while a simulator or Xcode is active.", .xcode),
            StorageLocation(name: "iOS simulator runtime assets", owner: "Xcode", kind: .system,
                            url: simulatorAssets,
                            guidance: "Manage unused runtimes in Xcode Settings → Components. Do not remove system asset files directly.", handoff: .xcode),
            location("Homebrew cache", "Homebrew", .rebuildable, "Library/Caches/Homebrew",
                     "Preview old downloads and versions with brew cleanup --dry-run.",
                     docs(URL(string: "https://docs.brew.sh/Manpage#cleanup-options-formulacask-")!)),
            location("Bun cache", "Bun", .rebuildable, ".bun/install/cache",
                     "Preview older packages with bun pm cache prune --dry-run. Removed packages are fetched on demand.",
                     docs(URL(string: "https://bun.com/docs/pm/global-cache")!)),
            location("uv cache", "uv", .rebuildable, ".cache/uv",
                     "Use uv cache prune for unused entries. The next install may need to fetch or rebuild packages.",
                     docs(URL(string: "https://docs.astral.sh/uv/concepts/cache/#clearing-the-cache")!)),
            location("Cargo registry downloads", "Cargo", .rebuildable, ".cargo/registry/cache",
                     "Cargo manages its global cache. Review its retention settings before changing them.",
                     docs(URL(string: "https://doc.rust-lang.org/cargo/reference/config.html#cache")!)),
            location("npm cache", "npm", .rebuildable, ".npm/_cacache",
                     "Use npm cache verify to check the cache and collect unneeded entries.",
                     docs(URL(string: "https://docs.npmjs.com/cli/commands/npm-cache")!)),
            location("Grype vulnerability database", "Grype", .rebuildable, "Library/Caches/grype/db",
                     "Grype can re-download this database after grype db delete. Leave it if you need to scan offline.",
                     docs(URL(string: "https://oss.anchore.com/docs/guides/vulnerability/database/")!)),
            location("CloudKit cache", "macOS", .system, "Library/Caches/CloudKit",
                     "Managed by macOS and iCloud. Do not delete sync state by hand.", .settings),
            location("Other Library caches", "Various apps", .appData, "Library/Caches",
                     "Excludes the separately listed caches. Review by app rather than deleting the whole folder."),
            location("Pictures and Photos libraries", "Photos and Finder", .personal, "Pictures",
                     "Contains originals or local library data. Manage Photos from its own library, not inside the bundle."),
            location("Local tool state and rollback copies", "Local tools", .retained, ".local/state",
                     "Check ownership and whether a restore is still needed. A quarantine on this volume still uses disk space."),
            location("Sjel release checkout", "Sjel", .retained, ".local/state/sjel/release",
                     "Keep the checkout and install receipts. Preview generated files with shell/clear-builds --all --preview."),
            location("Application Support", "Various apps", .appData, "Library/Application Support",
                     "Holds app data that may exist nowhere else. Review it in the app that owns it."),
            location("iCloud Drive files on this Mac", "iCloud Drive", .personal, "Library/Mobile Documents",
                     "Use Remove Download in Finder to keep a file only in iCloud. Deleting it removes it from every device."),
            location("Developer folder", "Repositories", .personal, "Developer",
                     "Source files and Git history. Large folders that Git ignores have their own rows."),
            location("Trash", "Finder", .trash, ".Trash",
                     "Review the Trash in Finder. Items still use space until permanently deleted."),
        ]
    }

    /// Data folders of tools with no installed program or app. Missing folders are dropped by `measure`.
    static func leftovers(home: URL, appRoots: [URL], footprints: [ToolFootprint],
                          programFolders: [String]) -> [StorageLocation] {
        let fm = FileManager.default
        func expand(_ path: String) -> String {
            path.hasPrefix("~/") ? home.appending(path: String(path.dropFirst(2))).path : path
        }
        func installed(_ footprint: ToolFootprint) -> Bool {
            let programs = footprint.programs.flatMap { program in
                program.contains("/") ? [home.appending(path: program).path]
                    : programFolders.map { "\(expand($0))/\(program)" }
            }
            let apps = footprint.apps.flatMap { app in appRoots.map { $0.appending(path: app).path } }
            return (programs + apps).contains { fm.fileExists(atPath: $0) }
        }
        return footprints.filter { !installed($0) }.flatMap { footprint in
            footprint.data.map { path in
                StorageLocation(
                    name: "\(footprint.tool): \(path)", owner: footprint.tool, kind: .leftover,
                    url: home.appending(path: path),
                    guidance: "No \(footprint.tool) program or app is installed. If you no longer use it, review the folder and move it to the Trash. Check first that no other tool reads it."
                )
            }
        }
    }

    /// Git repositories at most `depth` levels under each root. A repository's subfolders are not searched.
    static func repositories(under roots: [URL], depth: Int = repositoryDepth) -> [URL] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        func search(_ folder: URL, _ level: Int) -> [URL] {
            if fm.fileExists(atPath: folder.appending(path: ".git").path) { return [folder] }
            guard level < depth, let children = try? fm.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
            ) else { return [] }
            return children.sorted { $0.path < $1.path }.flatMap { child -> [URL] in
                let values = try? child.resourceValues(forKeys: keys)
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { return [] }
                return search(child, level + 1)
            }
        }
        return roots.flatMap { search($0, 0) }
    }

    /// Folders that git ignores in the repositories under `roots`: build output, environments, local review files.
    /// Git's ignore rules decide; Sjel keeps no list of folder names.
    static func ignoredInRepositories(_ roots: [URL], gaps: inout [String]) -> [StorageLocation] {
        let repos = repositories(under: roots)
        guard !repos.isEmpty else { return [] }
        guard let git = ["/opt/homebrew/bin/git", "/usr/bin/git"].first(where: FileManager.default.isExecutableFile) else {
            gaps.append("git not found; ignored folders in repositories were not listed.")
            return []
        }
        let collected = OSAllocatedUnfairLock(initialState: Array(repeating: (locations: [StorageLocation](), gap: String?.none), count: repos.count))
        DispatchQueue.concurrentPerform(iterations: repos.count) { index in
            let repo = repos[index]
            let output: Subprocess.Output
            do {
                output = try Subprocess.run(git, arguments: [
                    "-C", repo.path, "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z",
                ])
            } catch {
                collected.withLock { $0[index] = ([], "\(repo.path): \(error.localizedDescription)") }
                return
            }
            guard output.exitCode == 0 else {
                let message = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
                collected.withLock { $0[index] = ([], "\(repo.path): git ls-files failed: \(message)") }
                return
            }
            let name = repo.lastPathComponent
            let locations = output.stdoutText.split(separator: "\0").filter { $0.hasSuffix("/") }.map { path in
                StorageLocation(
                    name: "\(name): \(path.dropLast())", owner: name, kind: .ignored,
                    url: repo.appending(path: String(path), directoryHint: .isDirectory),
                    guidance: "Git ignores this folder in \(repo.path). It usually holds build output, an environment or local review files. Check the repository’s docs for what it holds and how to recreate it before you remove it.",
                    minimumBytes: ignoredMinimumBytes
                )
            }
            collected.withLock { $0[index] = (locations, nil) }
        }
        let results = collected.withLock { $0 }
        var all: [StorageLocation] = []
        for entry in results {
            if let gap = entry.gap { gaps.append(gap) }
            all.append(contentsOf: entry.locations)
        }
        return all
    }

    private static func collectApplications(in root: URL, locations: inout [StorageLocation], gaps: inout [String]) {
        do {
            let bundles = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "app" }
                .sorted { $0.path < $1.path }
            for bundle in bundles {
                if case .success(let info) = metadata(bundle), fileType(info) != S_IFDIR { continue }
                locations.append(StorageLocation(
                    name: bundle.deletingPathExtension().lastPathComponent, owner: "Applications",
                    kind: .application, url: bundle,
                    guidance: "Use the app’s uninstaller if it has one. In System Settings, choose General → Storage → Applications to review removals.", handoff: .settings
                ))
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // The user Applications folder is optional.
        } catch {
            gaps.append("\(root.path): \(error.localizedDescription)")
        }
    }

    private struct FileID: Hashable, Sendable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private struct PartialMeasurement: Sendable {
        let location: StorageLocation
        let baseBytes: Int64?
        let multiLinks: [(FileID, Int64)]
        let gaps: Int
        let firstGap: String?
        let isFolder: Bool
    }

    /// `excluding` names places inside the locations that belong to another row.
    static func measure(_ locations: [StorageLocation], excluding: [URL] = []) -> [StorageLocationItem] {
        let inspected = locations.map { ($0, metadata($0.url)) }
        // Compare identities, not paths: Foundation may return /private/var for /var, for example.
        let excluded = excluding.compactMap { (try? metadata($0).get()).map(FileID.init) }
        let roots = Set(inspected.compactMap { _, result in (try? result.get()).map(FileID.init) }).union(excluded)
        var measuredRoots: Set<FileID> = []
        let unique: [(StorageLocation, Result<stat, POSIXError>)] = inspected.filter { _, result in
            if case .success(let info) = result, !measuredRoots.insert(FileID(info)).inserted { return false }
            return true
        }
        guard !unique.isEmpty else { return [] }

        let partials = OSAllocatedUnfairLock(initialState: Array<PartialMeasurement?>(repeating: nil, count: unique.count))
        withUnsafeCurrentTask { current in
            // The worker threads have no current task. `isCancelled` is safe to read from any thread.
            nonisolated(unsafe) let task = current
            DispatchQueue.concurrentPerform(iterations: unique.count) { index in
                let (location, result) = unique[index]
                let measured = measurePartial(location, metadata: result, roots: roots) { task?.isCancelled ?? false }
                partials.withLock { $0[index] = measured }
            }
        }

        // Attribute hard-linked files deterministically in `locations` order so results match sequential traversal.
        var hardLinks: Set<FileID> = []
        let rows = partials.withLock { $0 }.compactMap { partial -> StorageLocationItem? in
            guard let partial else { return nil }
            let totalBytes: Int64?
            if let base = partial.baseBytes {
                var extra: Int64 = 0
                for (id, size) in partial.multiLinks where hardLinks.insert(id).inserted {
                    extra += size
                }
                totalBytes = base + extra
            } else {
                totalBytes = nil
            }
            return StorageLocationItem(location: partial.location, bytes: totalBytes, gaps: partial.gaps, firstGap: partial.firstGap, isFolder: partial.isFolder)
        }
        // Thresholds hide rows, not their bytes. The parent walk already skipped every nested root.
        var visible = rows.filter { $0.gaps > 0 || ($0.bytes ?? .max) >= $0.location.minimumBytes }
        var indices: [FileID: Int] = [:]
        for (index, row) in visible.enumerated() {
            if case .success(let info) = metadata(row.location.url) { indices[FileID(info)] = index }
        }
        for row in rows where row.gaps == 0 && (row.bytes ?? .max) < row.location.minimumBytes {
            var parent = row.location.url.deletingLastPathComponent()
            while parent.path != "/" && !parent.path.isEmpty {
                if case .success(let info) = metadata(parent), let index = indices[FileID(info)] {
                    let item = visible[index]
                    visible[index] = StorageLocationItem(location: item.location, bytes: item.bytes.map { $0 + (row.bytes ?? 0) },
                                                         gaps: item.gaps, firstGap: item.firstGap, isFolder: item.isFolder)
                    break
                }
                parent.deleteLastPathComponent()
            }
        }
        return visible.sorted { lhs, rhs in
            let left = lhs.bytes ?? -1
            let right = rhs.bytes ?? -1
            return left == right ? lhs.id < rhs.id : left > right
        }
    }

    private static func measurePartial(
        _ location: StorageLocation, metadata rootMetadata: Result<stat, POSIXError>,
        roots: Set<FileID>, isCancelled: () -> Bool
    ) -> PartialMeasurement? {
        let root = location.url
        var gaps = 0
        var firstGap: String?
        var isFolder = false
        func recordGap(_ url: URL, _ reason: String) {
            gaps += 1
            if firstGap == nil { firstGap = "\(url.path): \(reason)" }
        }
        func result(_ bytes: Int64?, multiLinks: [(FileID, Int64)] = []) -> PartialMeasurement {
            PartialMeasurement(location: location, baseBytes: bytes, multiLinks: multiLinks, gaps: gaps, firstGap: firstGap, isFolder: isFolder)
        }

        let rootStat: stat
        switch rootMetadata {
        case .success(let info): rootStat = info
        case .failure(let error) where error.code == .ENOENT: return nil
        case .failure(let error):
            recordGap(root, error.localizedDescription)
            return result(nil)
        }
        guard fileType(rootStat) == S_IFREG || fileType(rootStat) == S_IFDIR else {
            recordGap(root, "Not a regular file or directory (links are not followed).")
            return result(nil)
        }

        var localHardLinks: Set<FileID> = []
        var multiLinks: [(FileID, Int64)] = []
        var bytes: Int64 = 0
        func recordFile(_ info: stat) {
            let allocated = Int64(info.st_blocks) * Int64(S_BLKSIZE)
            if fileType(info) == S_IFREG && info.st_nlink > 1 {
                let id = FileID(info)
                if localHardLinks.insert(id).inserted {
                    multiLinks.append((id, allocated))
                }
            } else {
                bytes += allocated
            }
        }

        recordFile(rootStat)
        guard fileType(rootStat) == S_IFDIR, !isOnlyInCloud(rootStat) else { return result(bytes, multiLinks: multiLinks) }
        isFolder = !isPrivate(root) && (try? root.resourceValues(forKeys: [.isPackageKey]))?.isPackage != true
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
                                                            options: [], errorHandler: { url, error in
            recordGap(url, error.localizedDescription)
            return true
        }) else {
            recordGap(root, "Could not enumerate directory.")
            return result(nil)
        }
        for case let entry as URL in entries {
            if isCancelled() { return result(bytes, multiLinks: multiLinks) }
            switch metadata(entry) {
            case .failure(let error):
                recordGap(entry, error.localizedDescription)
                entries.skipDescendants()
            case .success(let info):
                if roots.contains(FileID(info)) {
                    entries.skipDescendants()
                    continue
                }
                guard info.st_dev == rootStat.st_dev else {
                    recordGap(entry, "Another volume; not traversed.")
                    entries.skipDescendants()
                    continue
                }
                if fileType(info) == S_IFREG || fileType(info) == S_IFDIR {
                    recordFile(info)
                }
                if isOnlyInCloud(info) { entries.skipDescendants() }
            }
        }
        return result(bytes, multiLinks: multiLinks)
    }

    /// Listing such a folder would ask the cloud for its contents. It uses no space here.
    private static func isOnlyInCloud(_ info: stat) -> Bool {
        fileType(info) == S_IFDIR && info.st_flags & UInt32(SF_DATALESS) != 0
    }

    private static func fileType(_ info: stat) -> mode_t { info.st_mode & S_IFMT }

    private static func metadata(_ url: URL) -> Result<stat, POSIXError> {
        var info = stat()
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return .failure(POSIXError(.EINVAL)) }
            guard lstat(path, &info) == 0 else { return .failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)) }
            return .success(info)
        }
    }
}
