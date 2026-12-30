import Foundation
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// The layout, the grouping and the steps of the storage map. All data is invented.
@MainActor struct StorageMapTests {
    nonisolated static func item(_ name: String, _ bytes: Int64?, _ kind: StorageKind = .rebuildable, owner: String = "Sample", isFolder: Bool = true) -> StorageLocationItem {
        .init(location: .init(name: name, owner: owner, kind: kind, url: URL(filePath: "/sample/\(name)"), guidance: "Invented."),
              bytes: bytes, gaps: bytes == nil ? 1 : 0, firstGap: bytes == nil ? "Permission denied" : nil, isFolder: isFolder)
    }

    // MARK: - Layout

    @Test(arguments: [CGSize(width: 1000, height: 500), CGSize(width: 300, height: 900), CGSize(width: 640, height: 640)])
    func areasFollowTheSizesWithoutOverlap(size: CGSize) {
        let bounds = CGRect(origin: CGPoint(x: 7, y: 3), size: size)
        let weights = [500.0, 300, 300, 120, 60, 60, 33, 12, 5, 1]
        let frames = Treemap.layout(weights, in: bounds)
        let scale = size.width * size.height / weights.reduce(0, +)
        for (frame, weight) in zip(frames, weights) {
            #expect(abs(frame.width * frame.height - weight * scale) < 0.01 * weight * scale)
            #expect(bounds.insetBy(dx: -0.01, dy: -0.01).contains(frame))
        }
        for first in frames.indices {
            for second in frames.indices where second > first {
                let shared = frames[first].intersection(frames[second])
                #expect(shared.isNull || shared.width * shared.height < 0.01, "\(first) and \(second)")
            }
        }
        #expect(frames.prefix(6).allSatisfy { max($0.width / $0.height, $0.height / $0.width) < 4 }, "The large ones are not strips")
        #expect(Treemap.layout(weights, in: bounds) == frames, "The same input gives the same map")
    }

    @Test func nothingAndZeroHaveNoArea() {
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 50)
        #expect(Treemap.layout([], in: bounds).isEmpty)
        #expect(Treemap.layout([0, 0], in: bounds) == [.zero, .zero])
        #expect(Treemap.layout([1, 2], in: .zero) == [.zero, .zero])
        #expect(Treemap.layout([0, 5, -3, .nan], in: bounds) == [.zero, bounds, .zero, .zero])
    }

    @Test func smallItemsShareOneTile() throws {
        let size = CGSize(width: 800, height: 400)
        let small = (0..<30).map { Self.item("small\($0)", 10) }
        let items = [Self.item("large", 60_000), Self.item("middle", 30_000), Self.item("unknown", nil), Self.item("empty", 0)] + small
        let tiles = StorageTile.tiles(items, in: size)
        #expect(tiles.map(\.id).prefix(2) == ["/sample/large", StorageTile.smallerID], "The rest takes the last item with it, so that its tile has room")
        #expect(tiles.count == 2)
        let rest = try #require(tiles.last)
        #expect(rest.smaller.count == 31 && rest.bytes == 30_300 && rest.canOpen && rest.removal == nil)
        #expect(tiles.reduce(0) { $0 + $1.bytes } == items.compactMap(\.bytes).reduce(0, +))

        // One small item needs no group, and equal sizes keep the order of their paths.
        #expect(StorageTile.tiles([Self.item("b", 5), Self.item("a", 5)], in: size).map(\.name) == ["a", "b"])
        #expect(StorageTile.tiles([Self.item("only", 5)], in: size).map(\.frame) == [CGRect(origin: .zero, size: size)])
        #expect(StorageTile.tiles([Self.item("unknown", nil)], in: size).isEmpty)
        #expect(StorageTile.tiles(items, in: .zero).isEmpty)
    }

    @Test func aMapHasFewTiles() {
        let tiles = StorageTile.tiles((0..<200).map { Self.item("same\($0)", 100) }, in: CGSize(width: 3000, height: 2000))
        #expect(tiles.count == StorageTile.limit + 1)
        #expect(tiles.allSatisfy { $0.frame.width * $0.frame.height >= StorageTile.minimumArea })
    }

    // MARK: - Keys and clicks

    @Test func arrowKeysMoveToTheNeighbour() {
        func tile(_ name: String, _ frame: CGRect) -> StorageTile { .init(content: .item(Self.item(name, 1)), bytes: 1, frame: frame) }
        let tiles = [tile("left", CGRect(x: 0, y: 0, width: 50, height: 100)), tile("top", CGRect(x: 50, y: 0, width: 50, height: 30)),
                     tile("bottom", CGRect(x: 50, y: 30, width: 50, height: 70)), tile("far", CGRect(x: 100, y: 0, width: 50, height: 100))]
        func next(_ from: String, _ direction: MoveCommandDirection) -> String? {
            StorageTile.next(from: "/sample/\(from)", direction, in: tiles).map { String($0.dropFirst(8)) }
        }
        #expect(next("left", .right) == "bottom", "The one at the middle of the edge")
        #expect(next("bottom", .up) == "top" && next("top", .down) == "bottom")
        #expect(next("top", .right) == "far" && next("top", .left) == "left")
        #expect(next("left", .left) == nil && next("left", .up) == nil)
        #expect(next("gone", .right) == "left", "A tile that is gone starts at the largest one")
    }

    @Test func theKeysReachEveryTile() {
        let sizes: [Int64] = [900, 700, 650, 300, 280, 200, 90, 88, 60, 55, 40, 38, 30]
        let tiles = StorageTile.tiles(sizes.enumerated().map { Self.item("item\($0.offset)", $0.element) }, in: CGSize(width: 900, height: 500))
        var reached: Set<String> = [tiles[0].id], open = [tiles[0].id]
        while let id = open.popLast() {
            for direction in [MoveCommandDirection.left, .right, .up, .down] {
                if let next = StorageTile.next(from: id, direction, in: tiles), reached.insert(next).inserted { open.append(next) }
            }
        }
        #expect(reached.count == tiles.count)
    }

    /// The first click opens the inspector, so another tile can be under the pointer at the second one.
    @Test func aDoubleClickOpensTheTileOfTheFirstClick() {
        let folder = StorageTile(content: .item(Self.item("folder", 1)), bytes: 1), other = StorageTile(content: .item(Self.item("other", 1)), bytes: 1)
        let file = StorageTile(content: .item(Self.item("file", 1, isFolder: false)), bytes: 1), rest = StorageTile(content: .smaller([Self.item("a", 1)]), bytes: 1)
        let here = CGPoint(x: 10, y: 10), there = CGPoint(x: 90, y: 10)
        var clicks = StorageClicks()
        func click(_ tile: StorageTile?, _ place: CGPoint, _ time: TimeInterval) -> StorageClicks.Step { clicks.click(tile, at: place, time: time, interval: 0.5) }
        #expect(click(folder, here, 0) == .select(folder.id) && click(other, here, 0.3) == .open(folder.id))
        #expect(click(folder, here, 1) == .select(folder.id) && click(folder, here, 2) == .select(folder.id), "Two slow clicks")
        #expect(click(folder, here, 3) == .select(folder.id) && click(other, there, 3.2) == .select(other.id), "Two places")
        #expect(click(file, here, 5) == .select(file.id) && click(file, here, 5.2) == .none, "A file does not open")
        #expect(click(rest, here, 7) == .open(rest.id) && click(folder, here, 7.2) == .none, "One click opens the smaller ones")
        #expect(click(nil, here, 9) == .none)
    }

    // MARK: - Filter and levels

    @Test func theFilterKeepsOneMeaning() {
        let items = [Self.item("cache", 5), Self.item("photos", 9, .personal), Self.item("tool", 2, .leftover), Self.item("trash", 1, .trash)]
        var map = StorageMapState()
        #expect(map.items(items).count == 4)
        map.filter = .comesBack
        #expect(map.items(items).map(\.location.name) == ["cache"])
        map.filter = .checkFirst
        #expect(map.items(items).map(\.location.name) == ["tool", "trash"])
        #expect(StorageRemoval(.ignored) == .checkFirst, "Git also ignores results that nothing rebuilds")
        map.open(smaller: [items[1]])
        #expect(map.items(items).map(\.location.name) == ["photos"], "A level shows its own items")
    }

    @Test func foldersOpenAndCloseInOrder() {
        let folder = Self.item("folder", 9), inner = Self.item("inner", 4), other = Self.item("other", 3)
        var map = StorageMapState()
        map.open(Self.item("file", 1, isFolder: false))
        #expect(map.opening == nil)
        map.open(folder)
        #expect(map.opening?.id == folder.id && map.levels.isEmpty && map.isOpen(folder.id))
        map.back()
        map.finish(.init(folder: folder, title: "folder", items: [inner]))
        #expect(map.levels.isEmpty, "A result that nobody waits for is dropped")
        map.open(folder)
        map.finish(.init(folder: other, title: "other", items: []))
        #expect(map.levels.isEmpty)
        map.finish(.init(folder: folder, title: "folder", items: [inner]))
        #expect(map.levels.map(\.title) == ["folder"] && map.opening == nil && map.isDeeper)
        #expect(map.back() == folder.id && !map.isDeeper && map.back() == nil)
        map.open(folder)
        #expect(map.levels.count == 1, "A measured folder opens at once")
        map.open(inner)
        map.go(to: 0)
        #expect(map.levels.isEmpty && map.opening == nil)
    }

    @Test func theInspectorFollowsTheOpenFolder() {
        let cache = Self.item("cache", 5), photos = Self.item("photos", 9, .personal), inner = Self.item("inner", 4)
        let report = StorageReport(items: [photos, cache], discoveryGaps: [], volumeCapacity: nil, volumeFree: nil)
        func shown(_ item: StorageLocationItem, _ map: StorageMapState, _ mode: AppInventoryView.StorageMode = .map) -> Bool {
            AppInventoryView(tab: .storage, fixture: .init(storage: report, storageMode: mode, storageMap: map, inspected: .storage(item.id))).shownInspected != nil
        }
        var map = StorageMapState()
        map.filter = .comesBack
        #expect(shown(cache, map) && !shown(photos, map))
        #expect(shown(photos, map, .list), "The filter belongs to the map")
        map.open(photos)
        map.finish(.init(folder: photos, title: "photos", items: [inner]))
        #expect(shown(inner, map) && shown(photos, map) && !shown(cache, map))
        #expect(!shown(inner, map, .list))
    }

    // MARK: - Inside a folder

    @Test func aFolderOpensWithoutLinksPrivateFoldersAndOtherRows() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "storage-map-\(UUID())", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }
        let outside = root.appending(path: "outside"), folder = root.appending(path: "folder")
        for path in ["outside", "folder/large/deep", "folder/small", "folder/own", "folder/Secrets", "folder/small/own", "folder/Sample.app/Contents"] {
            try fm.createDirectory(at: root.appending(path: path), withIntermediateDirectories: true)
        }
        func write(_ path: String, _ kilobytes: Int) throws { try Data(repeating: 7, count: kilobytes * 1024).write(to: root.appending(path: path)) }
        try write("outside/huge", 4096)
        try write("folder/large/deep/bytes", 512)
        try write("folder/small/bytes", 64)
        try write("folder/small/own/bytes", 2048)
        try write("folder/own/bytes", 1024)
        try write("folder/Secrets/key", 1024)
        try write("folder/.hidden", 128)
        try fm.createSymbolicLink(at: folder.appending(path: "link"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: folder.appending(path: "small/link"), withDestinationURL: outside)

        let parent = StorageLocation(name: "Folder", owner: "Sample", kind: .rebuildable, url: folder, guidance: "Rebuild it.")
        let rows = StorageScanner.measure([parent] + ["folder/own", "folder/small/own"].map {
            StorageLocation(name: $0, owner: "Sample", kind: .appData, url: root.appending(path: $0), guidance: "")
        })
        let report = StorageReport(items: rows, discoveryGaps: [], volumeCapacity: nil, volumeFree: nil)
        let item = try #require(rows.first { $0.location.name == "Folder" })
        #expect(item.isFolder)
        let level = try #require(await StorageScanner.children(of: item, in: report))
        #expect(level.items.map(\.location.name) == ["large", ".hidden", "small", "Sample.app"], "\(level.items.map(\.location.name))")
        #expect(level.items.map(\.isFolder) == [true, false, true, false], "An app is one thing")
        #expect(level.items.allSatisfy { $0.location.kind == .rebuildable && $0.location.guidance == "Part of Folder. Rebuild it." && $0.gaps == 0 })
        let small = try #require(level.items.first { $0.location.name == "small" }?.bytes)
        #expect(small >= 64 * 1024 && small < 256 * 1024, "Neither the link nor the other row counts")
        #expect(level.notes == ["1 with its own place in the overview", "1 private, not measured"])

        let secret = StorageScanner.childrenOnDisk(of: Self.childItem(folder.appending(path: "Secrets")), excluding: [])
        #expect(secret.items.isEmpty && secret.notes.count == 1)
        let link = StorageScanner.childrenOnDisk(of: Self.childItem(folder.appending(path: "link")), excluding: [])
        #expect(link.items.isEmpty && link.notes.count == 1, "A link is never followed")
        #expect(fm.fileExists(atPath: folder.appending(path: "own/bytes").path))

        let stopped = Task { await StorageScanner.children(of: item, in: report) }
        stopped.cancel()
        #expect(await stopped.value == nil)
    }

    private static func childItem(_ url: URL) -> StorageLocationItem {
        .init(location: .init(name: url.lastPathComponent, owner: "", kind: .appData, url: url, guidance: ""), bytes: 1, gaps: 0, firstGap: nil, isFolder: true)
    }

    // MARK: - Look

    @Test(arguments: [ColorScheme.light, .dark]) func theTextOnEachColourIsReadable(scheme: ColorScheme) {
        func light(_ color: Color.Resolved) -> Double {
            0.2126 * Double(color.linearRed) + 0.7152 * Double(color.linearGreen) + 0.0722 * Double(color.linearBlue)
        }
        for removal in StorageRemoval.allCases {
            let values = [light(removal.fill(scheme)), light(removal.ink(scheme))].sorted()
            #expect((values[1] + 0.05) / (values[0] + 0.05) >= 4.5, "\(removal.rawValue) in \(scheme)")
        }
        #expect(Set(StorageRemoval.allCases.map(\.symbol)).count == StorageRemoval.allCases.count)
    }

    @Test func longNamesBreakAtAWord() {
        #expect(StorageTileView.twoLines("Shared Rust builds") == "Shared Rust\nbuilds")
        #expect(StorageTileView.twoLines("shop: web/node_modules") == "shop: web/\nnode_modules")
        #expect(StorageTileView.twoLines("Archives") == "Archives")
    }

    nonisolated static let sample: StorageReport = {
        let gigabyte: Int64 = 1_000_000_000
        func entry(_ name: String, _ size: Double, _ kind: StorageKind, _ owner: String, _ isFolder: Bool = true) -> StorageLocationItem {
            item(name, Int64(size * Double(gigabyte)), kind, owner: owner, isFolder: isFolder)
        }
        let apps = (1...24).map { entry("Sample App \($0)", 0.9 / Double($0), .application, "Applications", false) }
        return StorageReport(items: [
            entry("Photo library", 96, .personal, "Photos", false), entry("DerivedData", 58, .rebuildable, "Xcode"),
            entry("Virtual disk", 44, .appData, "Containers", false), entry("Simulator devices", 31, .appData, "Xcode"),
            entry("Shared Rust builds", 27, .rebuildable, "Cargo"), entry("Developer folder", 25, .personal, "Repositories"),
            entry("Simulator runtimes", 22, .system, "Xcode"), entry("Application Support", 19, .appData, "Various apps"),
            entry("shop: node_modules", 14, .ignored, "shop"), entry("Video Editor", 12, .application, "Applications", false),
            entry("Archives", 9, .retained, "Xcode"), entry("Trash", 8, .trash, "Finder"),
            entry("uv cache", 7.5, .rebuildable, "uv"), entry("Homebrew packages", 7, .application, "Homebrew"),
            entry("Old Agent: .old-agent", 5, .leftover, "Old Agent"), entry("Music", 4.6, .personal, "Music"),
            entry("Bun cache", 3.4, .rebuildable, "Bun"), entry("npm cache", 2.2, .rebuildable, "npm"),
            entry("macOS assets", 6.1, .system, "macOS"), entry("Homebrew cache", 1.4, .rebuildable, "Homebrew"),
        ] + apps, discoveryGaps: [], volumeCapacity: 1_000_000_000_000, volumeFree: 210_000_000_000,
        changes: .init(since: Date(timeIntervalSince1970: 1_797_940_000), free: -18_000_000_000,
                       entries: [.init(path: "/sample/DerivedData", name: "DerivedData", bytes: 16_000_000_000)], unexplained: nil))
    }()

    @Test func drawsTheMapInBothAppearances() async throws {
        let folder = try #require(Self.sample.items.first { $0.location.name == "DerivedData" })
        var filtered = StorageMapState(), inside = StorageMapState(), measuring = StorageMapState()
        filtered.filter = .comesBack
        measuring.open(folder)
        inside.open(folder)
        inside.finish(.init(folder: folder, title: "DerivedData", items: [("Shop", 21), ("Garden", 14), ("Notes", 9), ("Weather", 6), ("ModuleCache", 5), ("Clock", 3)].map {
            Self.item($0.0, $0.1 * 1_000_000_000, owner: "Xcode")
        }, notes: ["1 private, not measured"]))
        let cases: [(String, AppInventoryView.Tab, AppInventoryFixture)] = [
            ("storage-map", .storage, .init(storage: Self.sample)),
            ("storage-map-inspector", .storage, .init(storage: Self.sample, inspected: .storage(folder.id))),
            ("storage-map-filter", .storage, .init(storage: Self.sample, storageMap: filtered)),
            ("storage-map-measuring", .storage, .init(storage: Self.sample, storageMap: measuring)),
            ("storage-map-folder", .storage, .init(storage: Self.sample, storageMap: inside)),
            ("storage-map-no-match", .storage, .init(storage: Self.sample, search: "no such text")),
        ]
        try await SecurityViewSnapshotTests.draw(cases)
    }

    @Test func theMapNeedsNoMoreRoomThanTheWindow() {
        let size = CGSize(width: 700, height: 420)
        let view = StorageMapView(items: Self.sample.items, level: 0, isDeeper: true, selected: nil, opening: nil,
                                  change: { _ in nil }, select: { _ in }, open: { _ in }, back: {})
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(host.frame.size == size && host.fittingSize.height < size.height, "\(host.fittingSize)")
    }

    @Test(arguments: [ColorScheme.light, .dark]) func drawsTheGlanceCard(scheme: ColorScheme) async throws {
        func image(_ place: CGPoint?) async throws -> NSBitmapImageRep {
            let pointer = StoragePointer(), size = CGSize(width: 900, height: 520)
            if let place {
                pointer.location = place
                pointer.tile = StorageMapView.hit(place, in: StorageTile.tiles(Self.sample.items, in: size))?.id
            }
            let view = StorageMapView(items: Self.sample.items, level: 0, isDeeper: true, selected: nil, opening: nil,
                                      change: { $0.hasSuffix("DerivedData") ? "+16 GB since 22 Dec" : nil }, select: { _ in }, open: { _ in }, back: {}, pointer: pointer)
                .frame(height: size.height)
            return try #require(try await SecurityViewSnapshotTests.render(view, width: size.width, scheme: scheme))
        }
        let plain = try await image(nil), hovered = try await image(CGPoint(x: 150, y: 420))
        try TodaySnapshotTests.save(hovered, as: "storage-map-glance-\(scheme == .dark ? "dark" : "light")")
        #expect(plain.tiffRepresentation != hovered.tiffRepresentation)
    }
}
