import XCTest

/// Today with the invented days of `TodayFixture`.
@MainActor
final class TodayUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func launch(_ day: String, at time: String = "09:41", _ more: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-today", day, "--ui-today-at", time] + more
        app.launch()
        XCTAssertTrue(app.navigationBars["Today"].appears(within: 10))
        return app
    }

    private func text(_ app: XCUIApplication, _ words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    func testAFullDayOpensEachList() {
        let app = launch("full")
        XCTAssertTrue(text(app, "in 1 h 19 min").appears(within: 5), "11:00 is 1 h 19 min after 09:41")
        XCTAssertTrue(text(app, "Dentist").appears(within: 5), "The next event leads")
        capture("full")
        // The first card leads to the calendar. The others open in place first.
        for (tile, button, title, row) in [("lead", nil, "Calendar", "Film night"), ("homelab", "needs.all", "Needs You", "Update alpha to 2.1"), ("tasks", "tasks.all", "Tasks", "Water the olive tree")] {
            app.buttons["sjel.today.\(tile)"].firstMatch.tap()
            if let button {
                let more = app.buttons["sjel.today.\(button)"].firstMatch
                XCTAssertTrue(more.appears(within: 5), "\(tile) must open in place")
                capture("open-\(tile)")
                more.tap()
            }
            XCTAssertTrue(app.navigationBars[title].appears(within: 5))
            XCTAssertTrue(text(app, row).appears(within: 5), "\(title) must list \(row)")
            if tile == "homelab" { XCTAssertTrue(text(app, "Nightly checks failed").appears(within: 5)) }
            capture("list-\(tile)")
            app.navigationBars[title].buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Today"].appears(within: 5))
        }
    }

    func testATaskIsFinishedOnTodayAndTakenBack() {
        let app = launch("full")
        let tile = app.buttons["sjel.today.tasks"].firstMatch
        XCTAssertTrue(tile.appears(within: 5))
        tile.tap()
        let tick = app.buttons["sjel.today.tick.Order the seeds"].firstMatch
        XCTAssertTrue(tick.appears(within: 5))
        capture("tasks-open")
        tick.tap()
        XCTAssertTrue(text(app, "Done: Order the seeds").appears(within: 5))
        XCTAssertTrue(tick.disappears(within: 5), "A finished task leaves the list")
        capture("tasks-done")
        app.buttons["sjel.today.undoTick"].firstMatch.tap()
        XCTAssertTrue(tick.appears(within: 5), "Undo brings the task back")
        // The task page finishes and takes back the records of the homelab.
        app.buttons["sjel.today.tasks.all"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Tasks"].appears(within: 5))
        let circle = app.buttons["sjel.tasks.tick.Water the olive tree"].firstMatch
        XCTAssertTrue(circle.appears(within: 5))
        circle.tap()
        XCTAssertTrue(text(app, "Done: Water the olive tree").appears(within: 5))
        capture("tasks-list-done")
        app.buttons["sjel.book.undo"].firstMatch.tap()
        XCTAssertTrue(circle.appears(within: 5), "Undo brings the task back")
    }

    func testAnInboxNoteIsDeletedRestoredAndFiled() {
        let app = launch("empty", at: "09:41", "--ui-inbox")
        app.buttons["sjel.today.inbox"].firstMatch.tap()
        app.buttons["sjel.today.inbox.all"].firstMatch.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Idea for the balcony'")).firstMatch
        XCTAssertTrue(row.appears(within: 5))
        capture("inbox")
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sjel.inbox.undo"].appears(within: 5))
        XCTAssertTrue(row.disappears(within: 5))
        capture("inbox-deleted")
        app.buttons["sjel.inbox.undo"].firstMatch.tap()
        XCTAssertTrue(row.appears(within: 5), "Undo brings the note back")
        // Later it comes back from the list of deleted notes.
        row.swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        let deleted = app.descendants(matching: .any)["sjel.inbox.deleted"].firstMatch
        XCTAssertTrue(deleted.appears(within: 5))
        deleted.tap()
        let restore = app.buttons["Restore Idea for the balcony"].firstMatch
        XCTAssertTrue(restore.appears(within: 5))
        capture("inbox-trash")
        restore.tap()
        XCTAssertTrue(app.staticTexts["No Deleted Notes"].appears(within: 5))
        app.navigationBars["Recently Deleted"].buttons.firstMatch.tap()
        XCTAssertTrue(row.appears(within: 5))
        row.tap()
        let menu = app.buttons["sjel.inbox.fileTo"].firstMatch
        XCTAssertTrue(menu.appears(within: 5))
        capture("inbox-note")
        menu.tap()
        app.buttons["Projects"].firstMatch.tap()
        XCTAssertTrue(text(app, "Filed to Projects").appears(within: 5))
        capture("inbox-filed")
    }
}
