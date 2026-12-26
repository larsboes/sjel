import Darwin
import SwiftUI
import Testing
import Foundation
@testable import Sjel

struct StorageScannerTests {
    @Test static func main() throws {
        let fm = FileManager.default
        let fixture = fm.temporaryDirectory.appending(path: "storage-review-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: fixture) }

        let home = fixture.appending(path: "home", directoryHint: .isDirectory)
        let caches = home.appending(path: "Library/Caches", directoryHint: .isDirectory)
        let brew = caches.appending(path: "Homebrew", directoryHint: .isDirectory)
        let grype = caches.appending(path: "grype/db", directoryHint: .isDirectory)
        let apps = fixture.appending(path: "Applications", directoryHint: .isDirectory)
        let app = apps.appending(path: "Fixture.app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        let runtime = fixture.appending(path: "runtime", directoryHint: .isDirectory)
        for directory in [brew, grype, contents, runtime] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let appFile = contents.appending(path: "binary")
        let runtimeFile = runtime.appending(path: "asset")
        let cacheFile = caches.appending(path: "generic")
        let brewFile = brew.appending(path: "download")
        let dbFile = grype.appending(path: "database")
        for file in [appFile, runtimeFile, cacheFile, brewFile, dbFile] {
            try Data(repeating: 0x5a, count: 64 * 1024).write(to: file)
        }
        let cacheHardLink = brew.appending(path: "also-in-other-caches")
        try fm.linkItem(at: cacheFile, to: cacheHardLink)
        try fm.createSymbolicLink(at: apps.appending(path: "Alias.app"), withDestinationURL: app)
        try fm.createSymbolicLink(at: caches.appending(path: "outside"), withDestinationURL: runtime)

        // Leftovers: "Gone" has data and no program; "Kept" has data and an installed app.
        let goneData = home.appending(path: ".gone", directoryHint: .isDirectory)
        let keptData = home.appending(path: ".kept", directoryHint: .isDirectory)
        for directory in [goneData, keptData, apps.appending(path: "Kept.app", directoryHint: .isDirectory)] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let footprints = [
            ToolFootprint(tool: "Gone", programs: ["gone-cli"], data: [".gone", ".gone-missing"]),
            ToolFootprint(tool: "Kept", apps: ["Kept.app"], data: [".kept"]),
        ]
        let leftovers = StorageScanner.leftovers(home: home, appRoots: [apps], footprints: footprints,
                                                 programFolders: ["~/bin"])
        #expect(leftovers.map(\.name) == ["Gone: .gone", "Gone: .gone-missing"], "Only uninstalled tools are listed")
        #expect(leftovers.allSatisfy { $0.kind == .leftover })
        try fm.createDirectory(at: home.appending(path: "bin"), withIntermediateDirectories: true)
        fm.createFile(atPath: home.appending(path: "bin/gone-cli").path, contents: Data())
        #expect(StorageScanner.leftovers(home: home, appRoots: [apps], footprints: footprints,
                                         programFolders: ["~/bin"]).isEmpty, "An installed program hides its data")
        try fm.removeItem(at: home.appending(path: "bin/gone-cli"))
        try fm.removeItem(at: apps.appending(path: "Kept.app"))
        try fm.removeItem(at: goneData)
        try fm.removeItem(at: keptData)

        let report = StorageScanner.scanOnDisk(home: home, applications: apps, simulatorAssets: runtime, systemLocations: [],
                                               footprints: [])
        let items = Dictionary(uniqueKeysWithValues: report.items.map { ($0.location.name, $0) })
        #expect(report.gaps == 0, "Unexpected scan gaps: \(report.discoveryGaps) \(report.items.compactMap(\.firstGap))")
        #expect(report.volumeCapacity ?? 0 > 0 && report.volumeFree != nil)
        #expect(items["Fixture"]?.bytes == blocks(app) + blocks(contents) + blocks(appFile), "Walk app bundle contents")
        #expect(items["Alias"] == nil, "Do not count symbolic app links as installed bundles")
        #expect(items["iOS simulator runtime assets"]?.bytes == blocks(runtime) + blocks(runtimeFile))
        #expect(items["Grype vulnerability database"]?.bytes == blocks(grype) + blocks(dbFile))
        #expect(items["Homebrew cache"]?.bytes == blocks(brew) + blocks(brewFile) + blocks(cacheFile))
        let otherCaches = items["Other Library caches"]?.bytes
        let expectedOtherCaches = blocks(caches) + blocks(grype.deletingLastPathComponent())
        #expect(otherCaches == expectedOtherCaches,
                     "Expected \(expectedOtherCaches) bytes excluding named subtrees and links, found \(String(describing: otherCaches))")
        #expect(report.items.count == 5 && items["Trash"] == nil, "Absent optional locations are not scan errors")

        let sparse = fixture.appending(path: "sparse.img")
        try Data(repeating: 0x7a, count: 4096).write(to: sparse)
        let logicalSize: UInt64 = 64 * 1024 * 1024
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: logicalSize)
        try handle.close()
        let link = fixture.appending(path: "link.img")
        try fm.createSymbolicLink(at: link, withDestinationURL: sparse)
        let locked = fixture.appending(path: "locked", directoryHint: .isDirectory)
        try fm.createDirectory(at: locked, withIntermediateDirectories: false)
        try Data([1]).write(to: locked.appending(path: "unreadable"))
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        let targets = [sparse, link, locked].map {
            StorageLocation(name: $0.lastPathComponent, owner: "Fixture", kind: .appData, url: $0, guidance: "")
        }
        let measured = Dictionary(uniqueKeysWithValues: StorageScanner.measure(targets).map { ($0.location.name, $0) })
        #expect(blocks(sparse) > 0 && blocks(sparse) < Int64(logicalSize))
        #expect(measured["sparse.img"]?.bytes == blocks(sparse), "Report allocation, not logical length")
        #expect(measured["link.img"]?.bytes == nil && measured["link.img"]?.gaps == 1, "A skipped root is not zero bytes")
        if geteuid() != 0 {
            #expect((measured["locked"]?.gaps ?? 0) > 0, "Report permission gaps")
        }
        // Ignored by git: git's rules pick the folders; nested repositories are not searched twice.
        let developer = fixture.appending(path: "Developer", directoryHint: .isDirectory)
        let repo = developer.appending(path: "group/repo", directoryHint: .isDirectory)
        for directory in ["out/run-1", "src", "deep/a/b/c/hidden-repo/.git"] {
            try fm.createDirectory(at: (directory.hasPrefix("deep") ? developer : repo).appending(path: directory),
                                   withIntermediateDirectories: true)
        }
        let initRepo = try Subprocess.run("/usr/bin/git", arguments: ["init", "-q", repo.path])
        #expect(initRepo.exitCode == 0, "git init: \(initRepo.stderrText)")
        try Data("/out/\n".utf8).write(to: repo.appending(path: ".gitignore"))
        try Data(repeating: 0x5a, count: 64 * 1024).write(to: repo.appending(path: "out/run-1/still.png"))
        try Data("x".utf8).write(to: repo.appending(path: "src/main.swift"))
        #expect(StorageScanner.repositories(under: [developer]).map { $0.resolvingSymlinksInPath().path }
                    == [repo.resolvingSymlinksInPath().path], "Depth limit stops before deep/a/b/c")
        var repoGaps: [String] = []
        let ignored = StorageScanner.ignoredInRepositories([developer], gaps: &repoGaps)
        #expect(repoGaps.isEmpty, "Unexpected git gaps: \(repoGaps)")
        #expect(ignored.map(\.name) == ["repo: out"] && ignored.allSatisfy { $0.kind == .ignored },
                "Only the ignored folder is listed, not untracked source")
        let floor = ignored.map { location in
            var location = location
            location.minimumBytes = 1
            return location
        } + [StorageLocation(name: "too small", owner: "Fixture", kind: .ignored,
                             url: repo.appending(path: "src"), guidance: "", minimumBytes: 1 << 30)]
        #expect(StorageScanner.measure(floor).map(\.location.name) == ["repo: out"], "Items under minimumBytes are dropped")

        let parent = StorageLocation(name: "Developer", owner: "Fixture", kind: .personal, url: developer, guidance: "")
        let together = StorageScanner.measure([parent] + ignored)
        #expect(together.count == 1 && together.first?.bytes == StorageScanner.measure([parent]).first?.bytes,
                "Hiding small ignored folders must not lose their allocation")

        print("Storage Review tests passed (app bundles, nested buckets, hard links, sparse bytes, scan gaps and ignored folders)")
    }

    @Test func configuredRootsAreExclusiveAndStayInHome() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appending(path: "storage-config-\(UUID())")
        defer { try? fm.removeItem(at: home) }
        let config = home.appending(path: "storage.json")
        let rust = home.appending(path: ".cargo-target")
        let child = home.appending(path: "Library/Application Support/Fixture")
        for folder in [rust, child, home.appending(path: "Applications"), home.appending(path: "external")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 3, count: 8192).write(to: folder.appending(path: "bytes"))
        }
        try fm.createSymbolicLink(at: home.appending(path: "alias"), withDestinationURL: home.appending(path: "external"))
        func scan(_ paths: [String]) throws -> StorageReport {
            let rows = paths.map { ["path": $0, "name": $0, "owner": "Test", "kind": "Rebuildable", "guidance": "Test"] }
            try JSONEncoder().encode(rows).write(to: config)
            return StorageScanner.scanOnDisk(home: home, configuration: config, applications: home.appending(path: "Applications"),
                                             simulatorAssets: home.appending(path: "runtime"), systemLocations: [], footprints: [])
        }
        let baseline = try scan([])
        let current = try scan([".cargo-target", "Library/Application Support/Fixture"])
        #expect(current.gaps == 0)
        #expect(current.items.contains { $0.id == rust.path && $0.location.kind == .rebuildable })
        #expect(current.measuredBytes == baseline.measuredBytes + Self.blocks(rust) + Self.blocks(rust.appending(path: "bytes")))
        let changed = StorageChanges(from: StorageSnapshot(baseline), to: current)
        #expect(changed.note != nil && changed.entries.isEmpty && changed.unexplained == nil)
        for paths in [["../outside"], ["/"], ["alias/bytes"], [".cargo-target", ".cargo-target"]] {
            let rejected = try scan(paths)
            #expect(rejected.configurationError != nil && rejected.gaps == 1)
        }
    }

    @MainActor @Test func storageComparisonNoticeRenders() throws {
        let plain = StorageChanges(since: .now, free: 1_000_000, entries: [], unexplained: nil)
        var changed = plain
        changed.note = "Storage locations changed. Only free space is comparable."
        func snapshotHeight(_ changes: StorageChanges) throws -> Int {
            let view = AppInventoryView.storageChanges(changes).frame(width: 350).fixedSize(horizontal: false, vertical: true)
            return try #require(ImageRenderer(content: view).cgImage).height
        }
        let height = try snapshotHeight(plain)
        #expect(height > 0)
        #expect(try snapshotHeight(changed) > height)
    }

    @Test func historyNamesWhatChanged() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "storage-history-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = StorageHistory(file: folder.appending(path: "history.jsonl"))
        func report(free: Int64, _ sizes: [(String, Int64?, Int)]) -> StorageReport {
            StorageReport(items: sizes.map { path, bytes, gaps in
                .init(location: .init(name: "Name of \(path)", owner: "", kind: .appData, url: URL(filePath: path), guidance: ""),
                      bytes: bytes, gaps: gaps, firstGap: nil)
            }, discoveryGaps: [], volumeCapacity: 500_000_000_000, volumeFree: free)
        }
        let now = Date.now
        let day: TimeInterval = 86_400
        #expect(history.baseline() == nil)
        try history.save(StorageSnapshot(report(free: 100_000_000_000, [("/old", 1, 0)]), at: now - 9 * day))
        try history.save(StorageSnapshot(report(free: 90_000_000_000, [
            ("/grew", 1_000_000_000, 0), ("/gone", 4_000_000_000, 0), ("/small", 10, 0), ("/locked", 5_000_000_000, 2), ("/half", 1_000_000_000, 9),
        ]), at: now - 2 * day))
        try (Data(contentsOf: history.file) + Data("{damaged\n".utf8)).write(to: history.file)

        let current = report(free: 70_000_000_000, [
            ("/grew", 21_000_000_000, 0), ("/small", 20, 0), ("/locked", 9_000_000_000, 0), ("/half", 3_000_000_000, 4),
        ])
        let changes = StorageChanges(from: try #require(history.baseline()), to: current)
        #expect(changes.free == -20_000_000_000)
        #expect(changes.entries.map(\.path) == ["/grew", "/gone"], "Small changes and folders with other gaps are left out")
        #expect(changes.entries.map(\.bytes) == [20_000_000_000, -4_000_000_000])
        #expect(changes.unexplained == 3_999_999_990)
        #expect(changes.note?.contains("2 paths") == true)

        // The scans of today never compare with each other, and the last one of the day stays.
        try history.save(StorageSnapshot(current, at: now))
        try history.save(StorageSnapshot(current, at: now))
        #expect(history.load().count == 3)
        #expect(history.baseline()?.free == 90_000_000_000)
        #expect(history.baseline(days: 7)?.free == 100_000_000_000)
    }

    private static func blocks(_ file: URL) -> Int64 {
        var info = stat()
        #expect(lstat(file.path, &info) == 0)
        return Int64(info.st_blocks) * Int64(S_BLKSIZE)
    }
}
