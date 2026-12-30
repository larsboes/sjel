import XCTest

/// Today with the invented days of `TodayFixture`.
@MainActor
final class TodayUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    /// The time of every test and screenshot, unless the day needs another one.
    private func launch(_ day: String, at time: String = "09:41", _ more: String..., title: String = "Today") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-today", day, "--ui-today-at", time] + more
        app.launch()
        XCTAssertTrue(app.navigationBars[title].appears(within: 10))
        return app
    }

    private func text(_ app: XCUIApplication, _ words: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    private func opens(_ card: XCUIElement) -> Bool {
        XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Open'"), object: card)], timeout: 5) == .completed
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

    func testADecisionIsAnsweredAndTakenBack() {
        let app = launch("full", at: "09:41", "--open-tab", "mac", title: "Needs You")
        let confirm = app.buttons["sjel.today.answer.confirm"].firstMatch
        XCTAssertTrue(confirm.appears(within: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "sjel.today.answer.confirm").count, 1, "Only a decision with answers has a button")
        capture("decision")
        confirm.tap()
        let undo = app.buttons["sjel.today.undoAnswer"].firstMatch
        XCTAssertTrue(undo.appears(within: 5))
        XCTAssertFalse(confirm.exists, "An answered decision leaves the list")
        capture("decision-answered")
        undo.tap()
        XCTAssertTrue(confirm.appears(within: 5), "Undo brings it back")
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = .light }
        capture("decision-dark")
        app.terminate()
        let large = launch("full", at: "09:41", "--open-tab", "mac", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL", title: "Needs You")
        let largeConfirm = large.buttons["sjel.today.answer.confirm"].firstMatch
        XCTAssertTrue(largeConfirm.appears(within: 5))
        for _ in 0..<6 where !largeConfirm.isHittable { large.swipeUp(velocity: .slow) }
        XCTAssertTrue(largeConfirm.isHittable)
        capture("decision-large")
    }

    func testOneCardIsOpenAtATime() {
        let app = launch("full")
        let lead = app.buttons["sjel.today.lead"].firstMatch
        XCTAssertTrue(lead.appears(within: 5))
        XCTAssertEqual(lead.value as? String, "Open")
        var before = lead
        for name in ["homelab", "tasks", "me", "inbox"] {
            let tile = app.buttons["sjel.today.\(name)"].firstMatch
            for _ in 0..<4 where !tile.isHittable { app.swipeUp(velocity: .slow) }
            tile.tap()
            XCTAssertTrue(opens(tile), name)
            XCTAssertEqual(before.value as? String, "Closed", "\(name) closes the card before it")
            before = tile
            capture("one-\(name)")
        }
        before.tap()
        XCTAssertTrue(opens(lead), "The first card opens again")
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = .light }
        capture("dark")
        app.buttons["sjel.today.homelab"].firstMatch.tap()
        XCTAssertTrue(opens(app.buttons["sjel.today.homelab"].firstMatch))
        capture("dark-homelab")
    }

    func testAMoodOnTodayStartsACheckIn() {
        let app = launch("empty", at: "19:30")
        let me = app.buttons["sjel.today.me"].firstMatch
        XCTAssertTrue(me.appears(within: 5))
        XCTAssertTrue(me.label.contains("Check in"), me.label)
        capture("evening")
        me.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Check in: '")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Check-In"].appears(within: 5))
    }

    /// The widgets Now and Needs You open these links.
    func testALinkOpensTheListOfToday() {
        for (tab, title) in [("mac", "Needs You"), ("calendar", "Calendar")] {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-testing", "--ui-today", "full", "--ui-today-at", "09:41", "--open-tab", tab]
            app.launch()
            XCTAssertTrue(app.navigationBars[title].appears(within: 10))
            app.terminate()
        }
    }

    func testATravelDayShowsTheJourneyOnce() {
        let app = launch("travel")
        XCTAssertTrue(app.buttons["sjel.today.leadAction"].appears(within: 5))
        XCTAssertTrue(text(app, "Departs in 35 min").exists)
        let calendar = app.buttons["sjel.today.calendar"].firstMatch
        XCTAssertTrue(calendar.label.contains("13:08") || calendar.label.contains("1:08"), "The next train comes before the walk: \(calendar.label)")
        capture("travel")
        calendar.tap()
        let trip = app.buttons["sjel.today.trip"].firstMatch
        XCTAssertTrue(trip.appears(within: 5))
        XCTAssertTrue(trip.label.contains("Gamma Pier"), trip.label)
        XCTAssertTrue(text(app, "Harbour walk").exists)
        XCTAssertFalse(text(app, "ICE 100 Alpha – Beta").exists, "The booked train replaces its calendar entry")
        XCTAssertLessThan(trip.frame.minY, text(app, "Dinner at the pier").frame.minY, "The 13:08 train comes before the dinner")
        capture("travel-calendar")
        app.buttons["sjel.today.lead"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sjel.today.leadAction"].appears(within: 5))
        app.buttons["sjel.today.leadAction"].tap()
        XCTAssertTrue(app.navigationBars["Travel"].appears(within: 5))
    }

    func testWithoutAnAnswerTheTripLeadsAndNothingReadsAsDone() {
        for (day, reason) in [("offline", "does not answer"), ("newer", "Update Sjel")] {
            let app = launch(day)
            XCTAssertTrue(text(app, reason).appears(within: 5))
            XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", reason)).count, 1, "The reason shows once")
            for tile in ["calendar", "tasks"] {
                let label = app.buttons["sjel.today.\(tile)"].firstMatch
                XCTAssertTrue(label.appears(within: 5))
                XCTAssertTrue(label.label.contains("Unknown"), label.label)
            }
            XCTAssertTrue(text(app, "Next trip").appears(within: 10), "The iPhone knows the next trip itself")
            XCTAssertEqual(app.buttons["sjel.today.retry"].exists, day == "offline")
            XCTAssertFalse(text(app, "Nothing").exists)
            capture(day)
            app.buttons["sjel.today.leadAction"].tap()
            XCTAssertTrue(app.navigationBars["Travel"].appears(within: 5))
            app.terminate()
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

    func testTheCaptureNoteIsReadableButCannotBeMoved() {
        let app = launch("empty")
        let tile = app.buttons["sjel.today.inbox"].firstMatch
        XCTAssertTrue(tile.appears(within: 5))
        tile.tap()
        XCTAssertFalse(text(app, "Newest").exists)
        app.buttons["sjel.today.inbox.all"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Inbox"].appears(within: 5))
        let row = text(app, "Quick captures")
        XCTAssertTrue(row.appears(within: 5))
        row.swipeLeft()
        XCTAssertFalse(app.buttons["Archive"].exists || app.buttons["Delete"].exists, "No action on a swipe")
        row.tap()
        XCTAssertTrue(text(app, "Fixture inbox item").appears(within: 5))
        XCTAssertTrue(app.buttons["Done"].appears(within: 5))
        for action in ["Archive", "Delete"] { XCTAssertFalse(app.buttons[action].exists, action) }
        XCTAssertFalse(text(app, "File to").exists)
        capture("capture-note")
    }

    func testAnOldAnswerShowsItsAge() {
        let app = launch("stale")
        XCTAssertTrue(text(app, "Dentist").appears(within: 5))
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "As of")).count, 1, "One line gives the age")
        capture("stale")
    }

    func testEverythingIsReachableAtAVeryLargeTextSize() {
        let app = launch("full", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL")
        func reach(_ id: String) -> XCUIElement {
            let element = app.buttons[id].firstMatch
            // A card opens and scrolls with an animation. XCTest fails when it asks for the hit point of a button that still moves.
            XCTAssertTrue(element.appears(within: 5), id)
            var before = CGRect.null
            for _ in 0..<20 where element.frame != before {
                before = element.frame
                RunLoop.current.run(until: .now.addingTimeInterval(0.2))
            }
            for _ in 0..<10 where !element.isHittable { app.swipeUp(velocity: .slow) }
            XCTAssertTrue(element.isHittable, id)
            XCTAssertLessThanOrEqual(element.frame.maxX, app.frame.maxX, "\(id) must fit the width")
            return element
        }
        capture("axxl-lead")
        for (tile, last) in [("homelab", "sjel.ios.homelab"), ("tasks", "sjel.today.tasks.all"), ("me", "sjel.today.reflect"), ("inbox", "sjel.today.inbox.all")] {
            reach("sjel.today.\(tile)").tap()
            _ = reach(last)
            capture("axxl-\(tile)")
        }
        // The other cards moved the page, so the last step starts again at the top.
        app.terminate()
        app.launch()
        reach("sjel.today.homelab").tap()
        reach("sjel.ios.homelab").tap()
        XCTAssertTrue(app.navigationBars["Homelab"].appears(within: 5))
    }
}
