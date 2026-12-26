import XCTest

@MainActor
final class SjelMacUITests: XCTestCase {
    private func makeFixtureVault() throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("sjel-mac-ui-fixture-\(UUID().uuidString)", isDirectory: true)
        let scansDir = dir.appendingPathComponent("Areas/Housing/Fixture-Flat/Scans", isDirectory: true)
        let itemsDir = dir.appendingPathComponent("Atlas/Items", isDirectory: true)
        try fm.createDirectory(at: scansDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: itemsDir, withIntermediateDirectories: true)
        try "---\ntype: place\n---\n\n# Fixture Flat\n\n## Scans\n"
            .write(to: dir.appendingPathComponent("Areas/Housing/Fixture-Flat/Fixture-Flat.md"), atomically: true, encoding: .utf8)
        try "---\ntype: item\nstatus: owned\ncategory: home\nwidth_cm: 60\ndepth_cm: 40\nheight_cm: 75\n---\n\n# Fixture Desk\n"
            .write(to: itemsDir.appendingPathComponent("Fixture Desk.md"), atomically: true, encoding: .utf8)
        return dir
    }

    func testMiniPlayerAndLibraryStayInWorkspace() throws {
        continueAfterFailure = false
        let vault = try makeFixtureVault()
        defer { try? FileManager.default.removeItem(at: vault) }
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tool", "rooms"]
        app.launchEnvironment["SJEL_VAULT"] = vault.path
        app.launch()

        let mini = app.buttons["soundscape.mini.open"]
        XCTAssertTrue(mini.waitForExistence(timeout: 10))
        mini.click()
        let library = app.buttons["soundscape.library.open"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 1)
        let current = library.label
        library.click()
        app.buttons["soundscape.library.close"].click()
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertEqual(library.label, current)
        library.click()
        app.buttons["soundscape.mode.study"].click()
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertTrue(library.label.contains("Study"))
        XCTAssertEqual(app.windows.count, 1)
        app.buttons["sjel.soundscape.popOut"].click()
        XCTAssertTrue(app.buttons["sjel.soundscape.pin"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 2)
    }

    func testSidebarNavigationAndCommandPalette() throws {
        continueAfterFailure = false
        let fixtureVault = try makeFixtureVault()
        defer { try? FileManager.default.removeItem(at: fixtureVault) }

        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tool", "today"]
        app.launchEnvironment["SJEL_VAULT"] = fixtureVault.path
        app.launch()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10), "Main Sjel workspace window should open in --ui-testing mode")

        XCTAssertTrue(app.buttons["Open Apps & Security"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.toolbars.buttons["Refresh"].firstMatch.exists)
        XCTAssertTrue(app.buttons["Inspect"].waitForExistence(timeout: 5), "A missing report must have a recovery action.")
        let roomsItem = app.descendants(matching: .any)["sjel.sidebar.rooms"]
        if roomsItem.waitForExistence(timeout: 5) {
            roomsItem.click()
            XCTAssertTrue(app.descendants(matching: .any)["sjel.rooms.workspacePicker"].waitForExistence(timeout: 5))
        }

        let soundscapeItem = app.descendants(matching: .any)["sjel.sidebar.soundscape"]
        if soundscapeItem.waitForExistence(timeout: 5) {
            soundscapeItem.click()
        }

        let appsItem = app.descendants(matching: .any)["sjel.sidebar.apps"]
        if appsItem.waitForExistence(timeout: 5) {
            appsItem.click()
            XCTAssertTrue(app.descendants(matching: .any)["sjel.apps.filterField"].waitForExistence(timeout: 5))
        }

        let paletteButton = app.buttons["sjel.toolbar.commandPalette"]
        XCTAssertTrue(paletteButton.waitForExistence(timeout: 5))
        paletteButton.click()
        app.typeKey(.escape, modifierFlags: [])
    }
}
