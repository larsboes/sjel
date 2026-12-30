import XCTest

/// The map of the web app, with the invented answers of `SampleHomelabServer`.
@MainActor
final class HomelabUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ link: String, environment: [String: String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launchEnvironment = environment
        app.launch()
        XCTAssertTrue(app.navigationBars["Today"].appears(within: 10))
        app.tabBars.firstMatch.buttons["Library"].tap()
        app.openLibraryPage(link)
        return app
    }

    private func text(_ app: XCUIApplication, _ words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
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
}
