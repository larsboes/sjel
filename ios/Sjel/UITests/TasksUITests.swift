import XCTest

/// The task page with the invented records of `PlanSample`.
@MainActor
final class TasksUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testLaterIsSortedAndSeveralTasksChangeTogether() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-today", "full", "--ui-today-at", "09:41"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Today"].appears(within: 10))
        let tile = app.buttons["sjel.today.tasks"].firstMatch
        XCTAssertTrue(tile.appears(within: 5))
        tile.tap()
        let all = app.buttons["sjel.today.tasks.all"].firstMatch
        XCTAssertTrue(all.appears(within: 5))
        all.tap()
        XCTAssertTrue(app.navigationBars["Tasks"].appears(within: 5))
        let sort = app.buttons["sjel.tasks.sort"].firstMatch
        // The list makes its rows late, and the capture field covers the last ones.
        for _ in 0..<6 where !sort.exists || sort.frame.maxY > app.frame.height * 0.7 { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(sort.exists)
        capture("tasks")

        // One task after the other, and one answer back.
        sort.tap()
        let title = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "3 left")).firstMatch
        XCTAssertTrue(title.appears(within: 5))
        let first = title.label
        capture("tasks-sort")
        app.buttons["sjel.sort.next"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "2 left")).firstMatch.appears(within: 5))
        app.buttons["sjel.sort.undo"].tap()
        XCTAssertTrue(title.appears(within: 5), "Undo brings the task back")
        XCTAssertEqual(title.label, first)
        app.buttons["sjel.sort.close"].tap()

        // Two tasks of two lists, one change, one undo.
        XCTAssertTrue(sort.appears(within: 5))
        // A pull at the top closes the page, so stop at the first row.
        let top = app.buttons["sjel.tasks.open.Water the olive tree"].firstMatch
        for _ in 0..<6 where !top.exists || top.frame.minY < app.navigationBars.firstMatch.frame.maxY { app.swipeDown(velocity: .slow) }
        app.buttons["sjel.tasks.filter"].firstMatch.tap()
        let select = app.buttons["Select Tasks"].firstMatch
        XCTAssertTrue(select.appears(within: 5))
        select.tap()
        for name in ["Water the olive tree", "Sort the tide photos"] {
            let row = app.buttons["sjel.tasks.open.\(name)"].firstMatch
            XCTAssertTrue(row.appears(within: 5))
            row.tap()
        }
        XCTAssertTrue(app.staticTexts["2 selected"].appears(within: 5))
        capture("tasks-select")
        app.buttons["sjel.tasks.change"].firstMatch.tap()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.appears(within: 5))
        capture("tasks-change")
        done.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Done: 2 tasks")).firstMatch.appears(within: 5))
        app.buttons["sjel.book.undo"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sjel.tasks.open.Water the olive tree"].firstMatch.appears(within: 5))

        // The next step of one project becomes a task.
        app.buttons["sjel.tasks.filter"].firstMatch.tap()
        app.buttons["Home"].firstMatch.tap()
        let make = app.buttons["sjel.project.step.task"].firstMatch
        XCTAssertTrue(make.appears(within: 5))
        capture("tasks-project")
        make.tap()
        XCTAssertTrue(app.buttons["sjel.tasks.open.Measure the shelf for the hall."].firstMatch.appears(within: 5))
        XCTAssertTrue(make.disappears(within: 5), "The step is a task already")
        app.buttons["sjel.project.step"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sjel.project.step.save"].appears(within: 5))
        capture("tasks-project-step")
    }
}
