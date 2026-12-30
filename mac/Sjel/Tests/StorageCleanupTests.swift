import Darwin
import Foundation
import os
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// The clean-up lists. All files are invented and lie in a temporary folder. No test uses the Trash.
@MainActor struct StorageCleanupTests {
    nonisolated static let now = Date(timeIntervalSince1970: 1_798_000_000)
    nonisolated static func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    /// A home folder that goes away with the test.
    final class Home {
        let url: URL
        private let fm = FileManager.default
        var configuration: URL { url.appending(path: "storage.json") }
        var applications: URL { url.appending(path: "System Apps") }
        var caskroom: URL { url.appending(path: ".caskroom") }

        init(protecting paths: [String] = []) throws {
            // The scan returns the paths of the file system, which have no link in them.
            let root = fm.temporaryDirectory.path.withCString { realpath($0, nil) }
            defer { free(root) }
            url = URL(filePath: String(cString: try #require(root))).appending(path: "storage-cleanup-\(UUID())", directoryHint: .isDirectory)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            let rows = paths.map { ["path": $0, "name": $0, "owner": "Sample", "kind": "Personal data", "guidance": "Invented."] }
            try JSONEncoder().encode(rows).write(to: configuration)
        }
        deinit { try? fm.removeItem(at: url) }

        @discardableResult func file(_ path: String, _ content: UInt8 = 1, kilobytes: Int = 256) throws -> URL {
            let file = url.appending(path: path)
            try folder(file.deletingLastPathComponent().path.replacing(url.path + "/", with: ""))
            try Data(repeating: content, count: kilobytes * 1024).write(to: file)
            return file
        }
        func folder(_ path: String) throws { try fm.createDirectory(at: url.appending(path: path), withIntermediateDirectories: true) }

        @discardableResult func app(_ name: String, bundle: String? = nil, in folder: String = "System Apps") throws -> URL {
            let app = url.appending(path: "\(folder)/\(name).app")
            try file("\(folder)/\(name).app/Contents/MacOS/\(name)")
            let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": bundle ?? "sample.\(name)"], format: .xml, options: 0)
            try plist.write(to: app.appending(path: "Contents/Info.plist"))
            return app
        }
    }

    nonisolated static func rules(lastUsed: [String: Date] = [:], added: Date? = ago(200), running: Set<String> = ["/sample/other"], kept: Set<String> = []) -> StorageCleanupRules {
        .init(now: now, minimumDuplicateBytes: 100 * 1024, chunkBytes: 64 * 1024, keptApps: kept,
              lastUsed: { lastUsed[$0.lastPathComponent] }, added: { _ in added }, runningPrograms: { running })
    }

    private func scan(_ home: Home, _ rules: StorageCleanupRules) throws -> StorageCleanupResult {
        try #require(StorageScanner.cleanupOnDisk(home: home.url, configuration: home.configuration, applications: home.applications,
                                                  caskroom: home.caskroom, rules: rules))
    }

    private func names(_ result: StorageCleanupResult, _ list: StorageCleanupItem.List) -> [String] {
        result.items(list).map { $0.url.path.components(separatedBy: "/").suffix(2).joined(separator: "/") }
    }

    // MARK: - Lists

    @Test func onlyAppsWithAKnownOldDateAreUnused() throws {
        let home = try Home()
        for name in ["Old", "Recent", "Unknown", "Kept", "Cask"] { try home.app(name) }
        try home.app("Mine", in: "Applications")
        try home.app("Editor", bundle: "com.apple.Editor")
        let running = try home.app("Running")
        try home.folder(".caskroom/cask/1.0")
        try FileManager.default.createSymbolicLink(at: home.caskroom.appending(path: "cask/1.0/Cask.app"), withDestinationURL: home.applications.appending(path: "Cask.app"))
        try FileManager.default.createSymbolicLink(at: home.applications.appending(path: "Alias.app"), withDestinationURL: running)
        let old = Self.ago(200)
        let dates = ["Old.app": old, "Recent.app": Self.ago(89), "Kept.app": old, "Cask.app": old, "Mine.app": Self.ago(91), "Editor.app": old, "Running.app": old, "Alias.app": old]
        let result = try scan(home, Self.rules(lastUsed: dates, running: [running.path + "/Contents/MacOS/helper"], kept: ["sample.kept"]))
        #expect(Set(names(result, .apps)) == ["System Apps/Old.app", "Applications/Mine.app"])
        #expect(result.homebrewApps == 1 && result.notes == ["1 app without a known last use"])
        let app = try #require(result.items(.apps).first { $0.name == "Old" })
        #expect(app.bytes >= 256 * 1024 && app.lastUsed == old && app.reason(at: Self.now) == "not opened for 6 months")

        let blind = try scan(home, Self.rules(lastUsed: dates, running: []))
        #expect(blind.items(.apps).isEmpty && blind.notes.count == 1, "Without the running programs Sjel cannot rule one out")
    }

    @Test func installersAreOldAndLieDirectlyInTheTwoFolders() throws {
        let home = try Home()
        for (index, path) in ["Downloads/Old.dmg", "Downloads/Opened.dmg", "Downloads/photo-backup.zip", "Downloads/notes.txt", "Downloads/project/data.zip",
                              "Downloads/.hidden.dmg", "Desktop/Tool.PKG", "Desktop/Tools.xip", "Documents/Other.dmg"].enumerated() {
            try home.file(path, UInt8(index + 1))
        }
        try home.folder("Downloads/Folder.pkg")
        let linked = try home.file("Downloads/Linked.zip", 40)
        try FileManager.default.linkItem(at: linked, to: home.url.appending(path: "Documents/Linked.zip"))
        let result = try scan(home, Self.rules(lastUsed: ["Opened.dmg": Self.ago(3)]))
        #expect(Set(names(result, .installers)) == ["Downloads/Old.dmg", "Desktop/Tool.PKG", "Desktop/Tools.xip"])
        let image = try #require(result.items(.installers).first { $0.name == "Old.dmg" })
        #expect(image.what == "Disk image" && image.lastUsed == nil && image.reason(at: Self.now) == "in Downloads for 6 months")
        #expect(try scan(home, Self.rules(added: Self.ago(10))).items(.installers).isEmpty)
    }

    @Test func duplicatesHaveTheSameContentAndTheirOwnSpace() throws {
        let home = try Home(), fm = FileManager.default
        let first = try home.file("Movies/a.mov"), second = try home.file("Desktop/b.mov")
        try home.file("Movies/other.mov", 2)
        try home.file("Movies/small-1", 3, kilobytes: 8)
        try home.file("Movies/small-2", 3, kilobytes: 8)
        // Equal at both ends, so only the whole content tells them apart.
        let middle = try home.file("Movies/middle.mov")
        let handle = try FileHandle(forWritingTo: middle)
        try handle.seek(toOffset: 128 * 1024)
        try handle.write(contentsOf: Data([9]))
        try handle.close()
        try fm.linkItem(at: try home.file("Movies/linked", 4), to: home.url.appending(path: "Movies/linked-2"))
        try home.file("Movies/not-linked", 4)

        let result = try scan(home, Self.rules())
        #expect(names(result, .duplicates) == ["Desktop/b.mov", "Movies/a.mov"], "\(names(result, .duplicates))")
        let item = try #require(result.items(.duplicates).first)
        #expect(item.copies.map(\.url.path) == [first.path] && item.bytes >= 256 * 1024 && item.isSizeCertain)
        #expect(item.reason(at: Self.now).hasPrefix("same content as “a.mov” in ") && item.id == second.path)
    }

    @Test func aCloneFreesNothingAndIsTheCopyThatStays() throws {
        let home = try Home()
        let original = try home.file("Movies/a.mov")
        try #require(clonefile(original.path, home.url.appending(path: "Movies/clone.mov").path, 0) == 0, "The temporary folder is on APFS")
        sync()
        var result = try scan(home, Self.rules())
        #expect(result.items.isEmpty && result.notes == ["2 copies that take no space of their own"])
        let own = try home.file("Movies/own.mov")
        result = try scan(home, Self.rules())
        let item = try #require(result.items.first)
        #expect(result.items.count == 1 && item.id == own.path && item.copies.count == 2)
        #expect(result.canPick(item, with: [item.id]), "The clones stay")
    }

    @Test func protectedPlacesAreNeverListed() throws {
        let home = try Home(protecting: ["Movies/Import"])
        try home.file("Movies/a.mov")
        for folder in ["Movies/Import", "Library/Data", "Developer/repo", "Notes/vault", "Pictures/Sample.photoslibrary/originals", "Pictures/Phone Backup", "Work/confidential",
                       "Movies/Editor.app/Contents", "Developer/plain/node_modules", ".cache", "Applications/Tool"] {
            try home.file("\(folder)/copy.mov")
        }
        try home.folder("Developer/repo/.git")
        try home.folder("Notes/vault/.obsidian")
        try FileManager.default.createSymbolicLink(at: home.url.appending(path: "Movies/link.mov"), withDestinationURL: home.url.appending(path: "Movies/a.mov"))
        #expect(try scan(home, Self.rules()).items.isEmpty)
        try home.file("Developer/plain/copy.mov")
        #expect(try names(scan(home, Self.rules()), .duplicates).count == 2, "The same content is found in an ordinary folder")

        try Data("[{}]".utf8).write(to: home.configuration)
        let result = try scan(home, Self.rules())
        #expect(result.problem != nil && result.items.isEmpty, "Without the list Sjel cannot know what to leave alone")
    }

    @Test func aScanStopsAndRunsInTheBackground() async throws {
        let home = try Home()
        try home.file("Movies/a.mov")
        try home.file("Movies/b.mov")
        #expect(StorageScanner.cleanupOnDisk(home: home.url, configuration: home.configuration, applications: home.applications, caskroom: home.caskroom,
                                             rules: Self.rules(), isCancelled: { true }) == nil)
        let priorities = OSAllocatedUnfairLock(initialState: [UInt32]())
        let (url, configuration, applications) = (home.url, home.configuration, home.applications)
        let found = await StorageScanner.cleanup(home: url, configuration: configuration, applications: applications, rules: Self.rules()) { _ in
            priorities.withLock { $0.append(qos_class_self().rawValue) }
        }
        #expect(found?.items.count == 2)
        #expect(Set(priorities.withLock { $0 }) == [QOS_CLASS_BACKGROUND.rawValue])
        let stopped = Task { await StorageScanner.cleanup(home: url, configuration: configuration, applications: applications, rules: Self.rules()) { _ in } }
        stopped.cancel()
        #expect(await stopped.value == nil)
    }

    @Test func theRunningProgramsHaveThisOne() {
        #expect(StorageScanner.runningPrograms().contains(Bundle.main.executablePath ?? ""))
    }

    // MARK: - Choice and Trash

    /// A Trash in the folder of the test.
    private func model(_ home: Home, _ result: StorageCleanupResult, refusing: Set<String> = []) throws -> StorageCleanupModel {
        try home.folder("Bin")
        let bin = home.url.appending(path: "Bin")
        let model = StorageCleanupModel(find: { _ in result }, programs: { ["/sample/other"] }, trash: { urls in
            var outcome = StorageTrashOutcome()
            for url in urls {
                if refusing.contains(url.lastPathComponent) { outcome.error = "Not allowed."; continue }
                let place = bin.appending(path: "\(UUID())-\(url.lastPathComponent)")
                try? FileManager.default.moveItem(at: url, to: place)
                outcome.places[url.path] = place
            }
            return outcome
        })
        model.result = result
        return model
    }

    @Test func oneCopyAlwaysStays() throws {
        let home = try Home()
        for name in ["a", "b", "c"] { try home.file("Movies/\(name)") }
        let model = try model(home, scan(home, Self.rules())), items = try #require(model.result?.items)
        #expect(items.count == 3)
        for item in items { model.toggle(item) }
        #expect(model.picked == Set(items.prefix(2).map(\.id)) && !model.canPick(items[2]))
        #expect(model.result?.bytes(model.picked) == items[0].bytes + items[1].bytes)
        model.toggle(items[0])
        #expect(model.canPick(items[2]))
    }

    @Test func pickedItemsMoveAndComeBack() async throws {
        let home = try Home(), fm = FileManager.default
        try home.file("Downloads/Old.dmg", 7)
        try home.file("Movies/a")
        try home.file("Movies/b")
        let model = try model(home, scan(home, Self.rules())), items = try #require(model.result?.items)
        #expect(items.count == 3)
        for item in items { model.toggle(item) }
        await model.moveToTrash(items.filter { model.picked.contains($0.id) })
        #expect(!fm.fileExists(atPath: items[0].id) && !fm.fileExists(atPath: items[1].id) && fm.fileExists(atPath: items[2].id))
        #expect(model.result?.items.isEmpty == true && model.picked.isEmpty && model.problem == nil, "The last copy is no duplicate any more")
        #expect(model.moved?.bytes == items[0].bytes + items[1].bytes)

        // Something new stands at one of the old places.
        try home.file("Movies/a", 9)
        model.undo()
        #expect(fm.fileExists(atPath: items[0].id) && model.moved == nil && model.problem != nil)
        #expect(try Data(contentsOf: URL(filePath: items[1].id)).first == 9, "The new file is not replaced")
        #expect(model.result?.items.map(\.id) == [items[0].id])
    }

    @Test func whatChangedSinceTheScanStays() async throws {
        let home = try Home(), fm = FileManager.default
        let app = try home.app("Old")
        let image = try home.file("Downloads/Old.dmg", 7), locked = try home.file("Downloads/Locked.dmg", 8)
        let first = try home.file("Movies/a"), second = try home.file("Movies/b")
        let result = try scan(home, Self.rules(lastUsed: ["Old.app": Self.ago(200)]))
        #expect(result.items.count == 5)
        let running = StorageScanner.readyForTrash(result.items(.apps), programs: [app.path + "/Contents/MacOS/Old"])
        #expect(running.ready.isEmpty && running.staying == ["Old is running"])

        let model = try model(home, result, refusing: ["Locked.dmg"])
        try home.file("Downloads/Old.dmg", 9, kilobytes: 300)
        try fm.removeItem(at: second)
        let picked = result.items.filter { [image.path, locked.path, first.path].contains($0.id) }
        #expect(picked.count == 3)
        await model.moveToTrash(picked)
        #expect([image, locked, first].allSatisfy { fm.fileExists(atPath: $0.path) }, "Changed, refused and the last copy")
        #expect(model.moved == nil && model.result?.items.count == 5)
        #expect(model.problem?.contains("Old.dmg changed since the scan") == true && model.problem?.contains("a has no other copy left") == true)
        #expect(model.problem?.contains("Not allowed.") == true)
        #expect(StorageScanner.readyForTrash(result.items(.duplicates), programs: []).ready.isEmpty, "Never all copies")
    }

    @Test func agesAreShort() {
        #expect([1, 45, 100, 400, 1200].map { StorageCleanupItem.age(Self.ago($0), at: Self.now) } == ["1 day", "45 days", "3 months", "13 months", "3 years"])
    }

    // MARK: - Look

    static let sample: StorageCleanupResult = {
        let gigabyte = 1_000_000_000.0, stamp = StorageStamp(stat())
        func item(_ list: StorageCleanupItem.List, _ path: String, _ what: String, _ size: Double, added: Double? = nil, used: Double? = nil, copies: [String] = [], certain: Bool = true) -> StorageCleanupItem {
            let url = path.hasPrefix("/") ? URL(filePath: path) : URL.homeDirectory.appending(path: path)
            return .init(list: list, name: list == .apps ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent, what: what, url: url,
                         bytes: Int64(size * gigabyte), added: added.map(ago), lastUsed: used.map(ago), stamp: stamp,
                         copies: copies.map { .init(url: .homeDirectory.appending(path: $0), stamp: stamp) }, isSizeCertain: certain)
        }
        let film = ["Movies/Coast/Coast final.mov", "Desktop/Coast final.mov", "Downloads/Coast final (1).mov"], talk = ["Documents/Talk.key", "Downloads/Talk old.key"]
        return .init(at: now, items: [
            item(.apps, "/Applications/Sample Studio.app", "App", 8.4, used: 420), item(.apps, "/Applications/Chess Trainer.app", "App", 2.1, used: 230),
            item(.apps, "/Applications/Old Scanner.app", "App", 0.4, used: 131),
            item(.installers, "Downloads/Sample Studio 4.dmg", "Disk image", 3.9, added: 420, used: 420), item(.installers, "Downloads/Course files.zip", "Zip file", 1.2, added: 96),
            item(.installers, "Desktop/Printer driver.pkg", "Installer package", 0.2, added: 45, used: 44),
        ] + film.map { path in item(.duplicates, path, "QuickTime movie", 6.2, used: path == film[0] ? 12 : nil, copies: film.filter { $0 != path }) }
            + talk.map { path in item(.duplicates, path, "Keynote presentation", 0.6, used: 300, copies: talk.filter { $0 != path }, certain: path == talk[0]) },
        homebrewApps: 2, notes: ["4 apps without a known last use", "2 copies that take no space of their own"])
    }()

    @Test func drawsTheListsInBothAppearances() async throws {
        func model(_ change: (StorageCleanupModel) -> Void = { _ in }) -> StorageCleanupModel {
            let model = StorageCleanupModel(find: { _ in nil }, programs: { [] }, trash: { _ in .init() })
            model.result = Self.sample
            change(model)
            return model
        }
        let picked = model { model in
            for index in [1, 3, 7, 8] { model.toggle(Self.sample.items[index]) }
        }
        let moved = model { model in
            let gone = Self.sample.items[3]
            model.moved = .init(items: [gone], places: [:], before: Self.sample)
            model.result = Self.sample.without([gone.id])
        }
        let cases: [(String, StorageCleanupModel, String)] = [
            ("storage-cleanup", model(), ""), ("storage-cleanup-picked", picked, ""), ("storage-cleanup-moved", moved, ""),
            ("storage-cleanup-first", model { $0.result = nil }, ""), ("storage-cleanup-scan", model { $0.stage = .comparing(3, of: 12) }, ""),
            ("storage-cleanup-empty", model { $0.result = .init(at: Self.now) }, ""), ("storage-cleanup-no-match", model(), "no such text"),
            ("storage-cleanup-problem", model { $0.result = .init(at: Self.now, problem: "Sjel cannot read storage.json, so it does not know which folders to leave alone.") }, ""),
        ]
        try await SecurityViewSnapshotTests.draw(cases.map { name, model, search in
            (name, .storage, .init(storage: StorageMapTests.sample, storageMode: .cleanup, storageCleanup: model, search: search))
        })
    }

    @Test func theConfirmationNamesTheItems() {
        let text = AppInventoryView.confirmation(Self.sample.items, limit: 2)
        #expect(text.hasPrefix("Sample Studio\nChess Trainer\nand 9 more\n\n") && text.hasSuffix("becomes free when you empty the Trash."))
    }
}
