import Foundation
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// What the Inventory tabs list and keep in the inspector. All data is invented.
@MainActor struct InventoryViewTests {
    static let inventory = AppInventorySnapshot(
        apps: [
            .init(id: "/sample/Draw.app", name: "Draw", bundleID: "com.example.draw", version: "2.0", path: "/sample/Draw.app",
                  signature: .developerID, isUserApp: true, lastUsedDate: .now.addingTimeInterval(-3600)),
            .init(id: "/sample/Old Player.app", name: "Old Player", bundleID: "com.example.player", version: "1.4", path: "/sample/Old Player.app",
                  signature: .unsigned, isUserApp: true, usageStatus: .unused, isDuplicateInstall: true),
        ],
        brewPackages: [
            .init(id: "cask:draw", name: "draw", installedVersion: "2.0", latestVersion: "3.0", isOutdated: true, isCask: true, isDeprecated: false,
                  homepage: "https://example.com/draw", appBundleNames: ["Draw.app"], appPaths: ["/sample/Draw.app"], isRunningApp: true, risk: .breaking, impactReasons: ["Major version bump", "Draw is open"]),
            .init(id: "cask:old-player", name: "old-player", installedVersion: "1.5", latestVersion: nil, isOutdated: false, isCask: true, isDeprecated: false,
                  homepage: nil, appBundleNames: ["Old Player.app"], appPaths: ["/sample/other/Old Player.app"]),
            .init(id: "formula:sample-lib", name: "sample-lib", installedVersion: "1.0", latestVersion: "1.0.1", isOutdated: true, isCask: false, isDeprecated: false,
                  homepage: nil, usedBy: ["sample-cli"], impactReasons: ["Patch release"]),
            .init(id: "formula:later", name: "later", installedVersion: "1.0", latestVersion: "1.1", isOutdated: true, isCask: false, isDeprecated: false,
                  homepage: nil, usedBy: ["sample-cli"], snoozed: true),
            .init(id: "formula:orphan", name: "orphan", installedVersion: "0.9", latestVersion: nil, isOutdated: false, isCask: false, isDeprecated: false,
                  homepage: nil, installedOnRequest: false, installedAsDependency: true),
            .init(id: "formula:gone", name: "gone", installedVersion: "4.2", latestVersion: nil, isOutdated: false, isCask: false, isDeprecated: true, homepage: nil),
        ],
        globalPackages: [
            .init(manager: .uvTool, name: "sample-tool", installedVersion: "1.0", latestVersion: "1.2", detail: "sample, sample-server", path: ""),
            .init(manager: .goBin, name: "sample-go", installedVersion: "0.3", latestVersion: nil, detail: "example.com/sample-go", path: "/sample/bin/sample-go"),
        ],
        launchAgents: [
            .init(id: "/sample/com.example.sync.plist", label: "com.example.sync", path: "/sample/com.example.sync.plist", scope: "user", executablePath: "/sample/bin/sync", targetMissing: true),
            .init(id: "/sample/com.example.clock.plist", label: "com.example.clock", path: "/sample/com.example.clock.plist", scope: "system"),
        ],
        radarItems: [
            .init(tool: "Draw", category: "App", status: "adopted", replaces: "old-draw", brew: "draw", url: "https://example.com/draw", notes: "Fast and local."),
            .init(tool: "newgrep", category: "CLI", status: "watching", replaces: "sample-lib", brew: "newgrep", url: "", notes: "Wait for Windows line endings."),
        ],
        feedTriageItems: [
            .init(id: "f1", title: "A small tool for large logs", url: "https://example.com/logs", feed: "Sample Feed", published: "2026-12-20", score: 3, whyMatched: ["cli", "logs"]),
        ]
    )

    static let storage = StorageReport(
        items: [
            .init(location: .init(name: "Simulators", owner: "Xcode", kind: .rebuildable, url: URL(filePath: "/sample/simulators"), guidance: "Remove old runtimes in Xcode.",
                                  handoff: .documentation(URL(string: "https://example.com/help")!)), bytes: 42_000_000_000, gaps: 0, firstGap: nil),
            .init(location: .init(name: "Old agent data", owner: "Sample CLI", kind: .leftover, url: URL(filePath: "/sample/.old-agent"), guidance: "The tool is gone. Check the folder, then delete it."),
                  bytes: 3_000_000_000, gaps: 2, firstGap: "Permission denied: /sample/.old-agent/state"),
        ],
        discoveryGaps: [], volumeCapacity: 1_000_000_000_000, volumeFree: 210_000_000_000,
        changes: .init(since: Date(timeIntervalSince1970: 1_797_940_000), free: -18_000_000_000,
                       entries: [.init(path: "/sample/simulators", name: "Simulators", bytes: 16_000_000_000),
                                 .init(path: "/sample/cache", name: "/sample/cache", bytes: -1_200_000_000)],
                       unexplained: 3_200_000_000)
    )

    static let projects = AppInventoryScanner.parseProjectsOverviewJSON(Data(#"""
    {"projects": [{"name": "own/beta", "display_name": "own/beta", "path": "/sample/beta", "last_commit": "2026-05-02", "is_dormant": true,
      "reclaimable_dirs": ["node_modules", ".venv"], "reclaimable_bytes": 900000000}]}
    """#.utf8))

    private func shown(_ item: InspectedItem, manager: AppInventoryView.GlobalManagerFilter = .homebrew, search: String = "") -> Bool {
        let fixture = AppInventoryFixture(inventory: Self.inventory, storage: Self.storage, manager: manager, projects: Self.projects, inspected: item, search: search)
        return AppInventoryView(tab: item.tab, fixture: fixture).shownInspected == item
    }

    /// The inspector has live actions, so it closes with its row, also when the item is gone.
    @Test func theInspectorFollowsTheRow() {
        #expect(shown(.app("/sample/Draw.app"), search: "example.draw"))
        #expect(!shown(.app("/sample/Draw.app"), search: "player"))
        #expect(!shown(.app("gone")))
        #expect(shown(.brew("cask:draw")))
        #expect(!shown(.brew("cask:draw"), manager: .uv))
        #expect(!shown(.brew("formula:later")), "snoozed packages are hidden")
        #expect(shown(.global("uv tool:sample-tool:"), manager: .uv))
        #expect(!shown(.global("uv tool:sample-tool:"), manager: .cargoGo))
        #expect(shown(.agent("/sample/com.example.clock.plist")))
        #expect(shown(.radar("newgrep"), search: "windows"))
        #expect(!shown(.radar("newgrep"), search: "draw"))
        #expect(shown(.feed("f1")))
        #expect(!shown(.feed("f1"), search: "no such text"))
        #expect(shown(.cleanup(.orphan("formula:orphan")), search: "ORPH"))
        #expect(!shown(.cleanup(.orphan("formula:orphan")), search: "gone"))
        #expect(shown(.cleanup(.deprecated("formula:gone")), search: "gone"))
        #expect(!shown(.cleanup(.caches("/sample/beta")), search: "gone"))
        #expect(shown(.storage("/sample/simulators"), search: "xcode"))
        #expect(!shown(.storage("/sample/simulators"), search: "removed"))
    }

    /// Two folders can hold a binary of the same name. Reveal must open the selected one.
    @Test func eachInstallationHasItsOwnIdentity() {
        let copies = ["/sample/bin/tool", "/sample/go/bin/tool"].map {
            GlobalPackageItem(manager: .goBin, name: "tool", installedVersion: "1.0", latestVersion: nil, detail: "", path: $0)
        }
        #expect(Set(copies.map(\.id)).count == 2)
        #expect(copies.first { $0.id == copies[1].id }?.path == "/sample/go/bin/tool")
    }

    /// Invented casks: `draw` installs `/sample/Draw.app`, `paint` names no path.
    @Test func onlyTheOwningCaskRemovesAnApp() {
        let json = #"""
        {"formulae": [], "casks": [
          {"token": "draw", "installed": "2.0", "artifacts": [{"app": ["Draw.app"], "target": "/sample/Draw.app"}]},
          {"token": "paint", "installed": "1.0", "artifacts": [{"app": ["Paint.app"]}]},
          {"token": "renamed", "installed": "1.0", "artifacts": [{"app": ["Source.app", {"target": "New Name.app"}], "target": "/sample/New Name.app"}]}]}
        """#
        let owners = CaskOwners(AppInventoryScanner.parseBrewInfoJSON(Data(json.utf8), outdatedMap: [:]))
        func removal(_ name: String, _ path: String) -> (id: String, note: String?) {
            let app = InstalledAppItem(id: path, name: name, bundleID: "", version: "1.0", path: path, signature: .developerID, isUserApp: true)
            let owner = owners.owner(name: name, path: path)
            return (AppInventoryView.removal(of: app, owner: owner).id, owner.note)
        }
        #expect(removal("Draw", "/sample/Draw.app") == ("brew-uninstall:true:draw", nil))
        #expect(removal("New Name", "/sample/New Name.app") == ("brew-uninstall:true:renamed", nil))
        // Another copy: the Trash gets the selected path, never the cask's.
        let copy = removal("Draw", "/sample/other/Draw.app")
        #expect(copy.id == "trash-app:/sample/other/Draw.app")
        #expect(copy.note?.contains("/sample/Draw.app") == true)
        let unclear = removal("Paint", "/sample/Paint.app")
        #expect(unclear.id == "trash-app:/sample/Paint.app")
        #expect(unclear.note?.contains("cannot tell") == true)
        #expect(removal("Other", "/sample/Other.app") == ("trash-app:/sample/Other.app", nil))
    }

    @Test func unsnoozeRemovesThePinThatApplies() {
        func pin(_ id: String, _ version: String, scope: String = "brew", target: String = "") -> UpdatePinItem {
            .init(id: id, scope: scope, target: target, package: "tool", version: version, reason: "", created: nil)
        }
        func active(_ pins: [UpdatePinItem], scope: String = "brew", target: String = "") -> String? {
            UpdatePinItem.active(in: pins, scope: scope, target: target, package: "tool", version: "2.0")?.id
        }
        #expect(active([pin("old", "1.0"), pin("now", "2.0")]) == "now")
        #expect(active([pin("old", "1.0"), pin("all", "*")]) == "all")
        #expect(active([pin("all", ""), pin("now", "2.0")]) == "now")
        #expect(active([pin("old", "1.0"), pin("project", "2.0", scope: "project")]) == nil)
        let projects = [pin("other", "2.0", scope: "project", target: "own/beta"), pin("this", "2.0", scope: "project", target: "own/alpha")]
        #expect(active(projects, scope: "project", target: "own/alpha") == "this")
    }

    /// A package can be in two Cleanup groups with different actions.
    @Test func cleanupListsAnItemOncePerGroup() {
        for entry: CleanupEntry in [.orphan("formula:orphan"), .agent("/sample/com.example.sync.plist"), .app("/sample/Old Player.app"),
                                    .deprecated("formula:gone"), .unusedTool("formula:gone"), .caches("/sample/beta")] {
            #expect(shown(.cleanup(entry)), "\(entry)")
        }
        #expect(!shown(.cleanup(.app("/sample/Draw.app"))))
        #expect(!shown(.cleanup(.agent("/sample/com.example.clock.plist"))))
        #expect(!shown(.cleanup(.orphan("formula:gone"))))
    }

    @Test func everyManagerHasOneFilter() {
        let listed = AppInventoryView.GlobalManagerFilter.allCases.flatMap(\.managers)
        #expect(listed.count == GlobalPackageManager.allCases.count)
        #expect(Set(listed.map(\.id)) == Set(GlobalPackageManager.allCases.map(\.id)))
    }

    @Test func drawsTheTabsInBothAppearances() async throws {
        func fixture(_ manager: AppInventoryView.GlobalManagerFilter = .homebrew, _ inspected: InspectedItem? = nil) -> AppInventoryFixture {
            .init(inventory: Self.inventory, storage: Self.storage, manager: manager, projects: Self.projects, inspected: inspected)
        }
        let cases: [(String, AppInventoryView.Tab, AppInventoryFixture)] = [
            ("inventory-apps", .apps, fixture()),
            ("inventory-apps-inspector", .apps, fixture(.homebrew, .app("/sample/Old Player.app"))),
            ("inventory-global", .brew, fixture()),
            ("inventory-global-inspector", .brew, fixture(.homebrew, .brew("cask:draw"))),
            ("inventory-uv-inspector", .brew, fixture(.uv, .global("uv tool:sample-tool:"))),
            ("inventory-agents-inspector", .agents, fixture(.homebrew, .agent("/sample/com.example.sync.plist"))),
            ("inventory-cleanup", .cleanup, fixture()),
            ("inventory-cleanup-inspector", .cleanup, fixture(.homebrew, .cleanup(.deprecated("formula:gone")))),
            ("inventory-radar", .radar, fixture()),
            ("inventory-radar-inspector", .radar, fixture(.homebrew, .radar("newgrep"))),
            ("inventory-storage", .storage, .init(storage: Self.storage, storageMode: .list)),
            ("inventory-storage-inspector", .storage, fixture(.homebrew, .storage("/sample/.old-agent"))),
            ("inventory-storage-empty", .storage, .init()),
        ]
        try await SecurityViewSnapshotTests.draw(cases)
    }
}
