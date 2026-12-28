import XCTest

/// The queue, the projects and the security scan, with the invented answers of `SampleHomelabServer`.
@MainActor
final class HomelabUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ link: String, _ more: String..., environment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"] + more
        app.launchEnvironment = environment
        app.launch()
        XCTAssertTrue(app.navigationBars["Today"].appears(within: 10))
        app.tabBars.firstMatch.buttons["Library"].tap()
        let row = app.buttons["sjel.library.\(link)"].firstMatch
        XCTAssertTrue(row.appears(within: 5))
        if link == "projects" { capture("library") }
        for _ in 0..<6 where !row.isHittable { app.swipeUp(velocity: .slow) }
        row.tap()
        return app
    }

    private func text(_ app: XCUIApplication, _ words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    func testAJobIsRetriedAndAnotherCancelledAfterAQuestion() {
        let app = launch("homelab")
        let failed = app.buttons["sjel.job.check"].firstMatch
        XCTAssertTrue(failed.appears(within: 10))
        XCTAssertTrue(app.staticTexts["Running"].appears(within: 5))
        // Longer than one refresh: a new answer must count as live at once.
        XCTAssertFalse(app.staticTexts["Was running"].appears(within: 12))
        XCTAssertTrue(text(app, "percent").exists, "A running job shows its progress")
        capture("queue")
        failed.tap()
        XCTAssertTrue(text(app, "The disk of birch is full").appears(within: 5))
        capture("queue-open")
        app.buttons["sjel.job.retry"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Retry Job"].firstMatch.appears(within: 5), "It must ask first")
        capture("queue-question")
        XCTAssertTrue(app.staticTexts["Failed"].exists, "Nothing happens before the answer")
        app.buttons["Retry Job"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Failed"].disappears(within: 8), "The job waits again")

        let tiles = app.buttons["sjel.job.tiles"].firstMatch
        tiles.tap()
        let cancel = app.buttons["sjel.job.cancel"].firstMatch
        XCTAssertTrue(cancel.appears(within: 5))
        cancel.tap()
        // The button of the question, not the one of the row.
        let sure = app.buttons.matching(NSPredicate(format: "label == 'Cancel Job' AND identifier != 'sjel.job.cancel'")).firstMatch
        XCTAssertTrue(sure.appears(within: 5), "It must ask first")
        sure.tap()
        XCTAssertTrue(tiles.disappears(within: 8), "A cancelled job moves to Finished")
        app.buttons["sjel.homelab.finished"].firstMatch.tap()
        XCTAssertTrue(tiles.appears(within: 5))
        capture("queue-finished")
    }

    func testProjectsAndSecurityShowWhatIsOpen() {
        let app = launch("projects")
        XCTAssertTrue(app.buttons["sjel.project.own/harbour-map"].firstMatch.appears(within: 10))
        capture("projects")
        app.buttons["Findings"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sjel.project.own/harbour-map"].firstMatch.disappears(within: 5))
        app.buttons["sjel.project.own/choir-site"].firstMatch.tap()
        XCTAssertTrue(text(app, "sample-images 0.3.1").appears(within: 5))
        XCTAssertTrue(text(app, "Add the summer concert").exists)
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        app.buttons["All"].firstMatch.tap()
        app.buttons["sjel.project.own/harbour-map"].firstMatch.tap()
        XCTAssertTrue(text(app, "A new major version").appears(within: 5))
        capture("project")
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        app.buttons["sjel.library.security"].firstMatch.tap()
        XCTAssertTrue(text(app, "Update sample-images to 0.3.4").appears(within: 5))
        capture("security")
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = .light }
        capture("security-dark")
    }

    func testWithoutAConnectionTheCopyShowsItsAgeAndOffersNoAction() {
        let app = launch("homelab", "--ui-today", "offline")
        let failed = app.buttons["sjel.job.check"].firstMatch
        XCTAssertTrue(failed.appears(within: 10))
        XCTAssertTrue(text(app, "As of").appears(within: 10))
        XCTAssertTrue(app.staticTexts["Was running"].exists)
        XCTAssertFalse(text(app, "min left").exists, "An old copy cannot say how long a job takes")
        failed.tap()
        XCTAssertTrue(text(app, "The disk of birch is full").appears(within: 5))
        XCTAssertFalse(app.buttons["sjel.job.retry"].exists)
        capture("queue-offline")
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        app.buttons["sjel.library.projects"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sjel.project.own/harbour-map"].firstMatch.appears(within: 10))
        XCTAssertTrue(text(app, "As of").appears(within: 5))
        capture("projects-offline")
    }

    func testTheHomelabPagesFitTheLargestText() {
        let size = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"]
        let app = launch("homelab", size[0], size[1])
        let failed = app.buttons["sjel.job.check"].firstMatch
        XCTAssertTrue(failed.appears(within: 10))
        failed.tap()
        let retry = app.buttons["sjel.job.retry"].firstMatch
        for _ in 0..<8 where !retry.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(retry.isHittable)
        XCTAssertLessThanOrEqual(retry.frame.maxX, app.frame.maxX)
        capture("axxl-queue")
        app.navigationBars.firstMatch.buttons.firstMatch.tap()
        let projects = app.buttons["sjel.library.projects"].firstMatch
        for _ in 0..<8 where !projects.isHittable { app.swipeUp(velocity: .slow) }
        projects.tap()
        XCTAssertTrue(app.buttons["sjel.project.own/harbour-map"].firstMatch.appears(within: 10))
        capture("axxl-projects")
    }

    func testToolsAndTheMapLeadToEachOther() {
        let app = launch("tools")
        let svelte = app.buttons["sjel.tool.Svelte"].firstMatch
        XCTAssertTrue(svelte.appears(within: 10))
        capture("tools")
        app.buttons["Hold"].firstMatch.tap()
        XCTAssertTrue(svelte.disappears(within: 5))
        app.buttons["All"].firstMatch.tap()
        svelte.tap()
        XCTAssertTrue(text(app, "instead of React").appears(within: 5))
        capture("tools-open")
        app.buttons["sjel.tool.map"].firstMatch.tap()

        let middle = app.descendants(matching: .any)["sjel.map.middle"].firstMatch
        XCTAssertTrue(middle.appears(within: 10))
        XCTAssertTrue(middle.label.contains("Svelte"))
        capture("map-tool")
        app.buttons["sjel.map.node.project:own/harbour-map"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sjel.map.more"].appears(within: 5), "Ten neighbours do not fit")
        XCTAssertTrue(middle.label.contains("harbour-map"))
        capture("map-project")
        app.buttons["sjel.map.more"].tap()
        let row = app.buttons["sjel.map.row.package:sample-dates"].firstMatch
        for _ in 0..<6 where !row.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.isHittable, "The list has every neighbour")
        app.buttons["sjel.map.list"].firstMatch.tap()

        app.buttons["sjel.map.find"].firstMatch.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.appears(within: 5))
        field.tap()
        field.typeText("tide")
        let found = app.buttons["sjel.map.found.project:clients/tide-clock"].firstMatch
        XCTAssertTrue(found.appears(within: 5))
        capture("map-find")
        found.tap()
        XCTAssertTrue(middle.appears(within: 5))
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = .light }
        XCTAssertTrue(app.buttons["sjel.map.node.technology:MapLibre"].appears(within: 5))
        capture("map-dark")
        app.buttons["sjel.map.open"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["tide-clock"].appears(within: 5))
    }

    /// The page of the web app inside the app, as the owner gets it from the homelab.
    func testTheMapOpensAsAWebPageAndLeadsBack() {
        let page = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../web/src/lib/screens/map.html").standardized
        let app = launch("map", environment: ["SJEL_MAP_SCREEN": page.path])
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.buttons["Connections"].firstMatch.appears(within: 20))
        XCTAssertTrue(web.buttons["List"].firstMatch.isHittable, "The title bar must not cover the buttons")
        capture("map-web")
        web.buttons["List"].firstMatch.tap()
        let svelte = web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Svelte'")).firstMatch
        XCTAssertTrue(svelte.appears(within: 5))
        // The end of the list scrolls clear of the tab bar.
        web.swipeUp()
        capture("map-web-list")
        XCTAssertLessThan(svelte.frame.maxY, app.tabBars.firstMatch.frame.minY)
        svelte.tap()
        web.buttons["Connections"].firstMatch.tap()
        capture("map-web-connections")
        web.buttons["Open the details"].firstMatch.tap()
        XCTAssertTrue(text(app, "instead of React").appears(within: 10))
    }

    func testTheMapIsAListAtTheLargestText() {
        let app = launch("map", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL")
        let row = app.buttons["sjel.map.row.technology:SQLite"].firstMatch
        XCTAssertTrue(app.buttons["sjel.map.open"].firstMatch.appears(within: 10))
        for _ in 0..<8 where !row.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.isHittable)
        XCTAssertLessThanOrEqual(row.frame.maxX, app.frame.maxX)
        capture("axxl-map")
    }

    func testGitHubShowsStarsAndFindsARepository() {
        let app = launch("repositories")
        let tiles = app.buttons["sjel.repository.sample/tiles"].firstMatch, own = app.buttons["sjel.repository.sample/harbour-map"].firstMatch
        XCTAssertTrue(tiles.appears(within: 10))
        XCTAssertTrue(text(app, "17 stars").exists, "The stars of the own repositories together")
        capture("github")
        app.buttons["Own"].firstMatch.tap()
        XCTAssertTrue(tiles.disappears(within: 5))
        own.tap()
        XCTAssertTrue(app.buttons["Open on GitHub"].appears(within: 5))
        capture("github-open")
        app.buttons["All"].firstMatch.tap()
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("rust")
        XCTAssertTrue(tiles.appears(within: 5))
        XCTAssertTrue(own.disappears(within: 5))
    }
}
