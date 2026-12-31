import XCTest

@MainActor
final class SjelIOSUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testSoundAlarmAndNightPlanStartNothingByThemselves() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "soundscape"]
        app.launch()
        let home = app.buttons["soundscape.home.open"].firstMatch
        XCTAssertTrue(home.appears(within: 10))
        home.tap()
        let library = app.buttons["soundscape.library.open"]
        XCTAssertTrue(library.appears(within: 5))
        library.tap()
        let relax = app.buttons["soundscape.mode.relax"]
        for _ in 0..<6 where !relax.isHittable { app.scrollViews.firstMatch.swipeUp() }
        relax.tap()
        let sound = app.buttons["soundscape.settings.sound"]
        XCTAssertTrue(sound.appears(within: 5))
        capture("Listen page")
        sound.tap()
        let done = app.buttons["soundscape.settings.close"]
        XCTAssertTrue(done.appears(within: 5))
        let breathing = app.switches["soundscape.breath.enabled"]
        XCTAssertTrue(breathing.appears(within: 5))
        if (breathing.value as? String) != "1" { breathing.tap() }
        let bell = app.staticTexts["Interval bell"]
        XCTAssertTrue(bell.appears(within: 5))
        XCTAssertLessThan(bell.frame.height, bell.frame.width)
        capture("Breathing and interval bell")
        done.tap()
        app.buttons["soundscape.settings.alarm"].tap()
        XCTAssertTrue(app.staticTexts["soundscape.alarm.noTimer"].appears(within: 5))
        capture("Headphone alarm without a timer")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertEqual(app.buttons["soundscape.playPause"].label, "Play soundscape")

        // A sleep sound shows the plan of the night. Its changes do not start it.
        library.tap()
        let bowls = app.buttons["soundscape.night.resonantBowls"]
        for _ in 0..<12 where !bowls.isHittable { app.scrollViews.firstMatch.swipeUp() }
        bowls.tap()
        XCTAssertTrue(library.appears(within: 5))
        XCTAssertTrue(library.label.contains("Sleep"))
        let start = app.buttons["Start Night"]
        XCTAssertTrue(start.appears(within: 5))
        app.buttons["soundscape.sleep.edit"].tap()
        XCTAssertTrue(done.appears(within: 5))
        XCTAssertTrue(app.descendants(matching: .any)["soundscape.sleep.kind"].appears(within: 5))
        capture("Sleep plan")
        done.tap()
        XCTAssertTrue(start.appears(within: 5))
    }

    func testTabNavigationAndVaultFixtureSections() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()

        // Core tabs should be present.
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.appears(within: 10))
        for tab in ["Today", "Map", "Sound", "Library", "Search"] {
            XCTAssertTrue(app.buttons[tab].firstMatch.exists, "Expected the \(tab) tab")
        }

        // Each page of the Library opens with the fixture vault.
        tabBar.buttons["Library"].tap()
        XCTAssertTrue(app.staticTexts["Plan"].appears(within: 5))
        XCTAssertTrue(app.staticTexts["Home"].exists && app.staticTexts["Workshop"].exists)
        XCTAssertFalse(app.buttons["sjel.library.homelab"].exists, "A rare screen waits under More Screens")
        capture("Library")
        for (page, title) in [("inbox", "Inbox"), ("reflect", "Reflect"), ("homelab", "Homelab")] {
            openLibrary(app, page, title)
            app.navigationBars[title].buttons.firstMatch.tap()
        }
        openLibrary(app, "rooms", "Rooms")
        let fixtureFlat = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "Fixture-Flat")).firstMatch
        XCTAssertTrue(fixtureFlat.appears(within: 5), "Expected the Fixture-Flat row in Rooms")
        app.navigationBars["Rooms"].buttons.firstMatch.tap()
        openLibrary(app, "gallery", "Gear")
        XCTAssertTrue(app.buttons["sjel.gear.select"].firstMatch.appears(within: 5))
        capture("Gear gallery from Library")
        app.navigationBars["Gear"].buttons.firstMatch.tap()
        openLibrary(app, "gear", "Gear")
        // The item list for 3D scans starts collapsed.
        let itemList = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "3D Scan an Existing Item")).firstMatch
        XCTAssertTrue(itemList.appears(within: 5), "Expected the 3D scan list in Gear")
        itemList.tap()
        let fixtureItem = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "Desk Lamp")).firstMatch
        XCTAssertTrue(fixtureItem.appears(within: 5), "Expected the Desk Lamp item in Gear")

        // A scroll in the Library shrinks the tab bar to the open tab. A tap on it brings all tabs back.
        if !tabBar.buttons["Map"].exists { tabBar.buttons["Library"].tap() }
        XCTAssertTrue(tabBar.buttons["Map"].appears(within: 5), "All tabs come back")
        tabBar.buttons["Map"].tap()
        XCTAssertTrue(app.navigationBars["Map"].appears(within: 5))
    }

    private func openLibrary(_ app: XCUIApplication, _ page: String, _ title: String) {
        app.openLibraryPage(page)
        XCTAssertTrue(app.navigationBars[title].appears(within: 5), "\(title) must open")
    }

    func testSearchOpensTheSelectedTripAndPlace() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-today", "offline", "--sample-trip", "offline"]
        app.launch()
        let tab = app.buttons["Search"].firstMatch
        XCTAssertTrue(tab.appears(within: 10))
        tab.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.appears(within: 5))
        field.tap()
        field.typeText("salt")
        let place = app.buttons["sjel.search.place"].firstMatch
        XCTAssertTrue(place.appears(within: 5))
        capture("Find saved trips and places")
        place.tap()
        XCTAssertTrue(app.staticTexts["Along the boardwalk"].appears(within: 5))
        capture("Saved place from Search")
        app.navigationBars["Salt Pier"].buttons.firstMatch.tap()
        let trips = app.buttons.matching(identifier: "sjel.search.trip")
        XCTAssertTrue(trips.firstMatch.appears(within: 5))
        XCTAssertEqual(trips.count, 2)
        trips.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["sjel.trip.packing"].firstMatch.appears(within: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved yesterday'")).firstMatch.exists)
        capture("Saved trip from Search")
        app.navigationBars["Trip"].buttons.firstMatch.tap()
        XCTAssertTrue(trips.firstMatch.appears(within: 5))
        trips.element(boundBy: 1).tap()
        // The simulator has no web address. Another trip must never show the cached plan.
        XCTAssertTrue(app.staticTexts["No Web Address"].appears(within: 5))
        XCTAssertFalse(app.buttons["sjel.trip.packing"].exists)
    }

    /// Every link that a widget, control, Live Activity, notification or the Mac opens on the phone.
    func testEverySjelLinkOpensItsPlace() throws {
        let places: [(link: String, title: String)] = [
            ("soundscape", "Sound"),
            ("today", "Today"),
            ("calendar", "Calendar"),
            ("mac", "Needs You"),
            ("headphones", "Headphone Alarm"),
            ("reflect", "Reflect"),
            ("reflect/checkin", "Check-In"),
            ("vault", "Library"),
            ("rooms", "Rooms"),
            ("gear", "Gear"),
            ("bike", "VanMoof S3 / X3"),
            ("transit", "Travel"),
            ("homelab", "Homelab"),
        ]
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        for place in places {
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://\(place.link)")))
            XCTAssertTrue(app.navigationBars[place.title].appears(within: 10), "sjel://\(place.link) must open \(place.title)")
        }
        XCTAssertTrue(app.buttons["sjel.machine.example-node"].firstMatch.appears(within: 10), "Expected the node from HomelabFixture")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sjel.machine.'")).count, 3, "A UI test must not know a real node")
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://soundscape/sleep")))
        XCTAssertTrue(app.buttons["soundscape.library.open"].appears(within: 10), "The sleep link must open the player")
        XCTAssertTrue(app.buttons["soundscape.sleep.edit"].appears(within: 5), "The sleep link must show the sleep plan, whatever sound is selected")
        capture("Sleep page")
        let history = app.buttons["soundscape.sleep.history"].firstMatch
        XCTAssertTrue(history.appears(within: 5))
        for _ in 0..<3 where !history.isHittable { app.swipeUp() }
        history.tap()
        XCTAssertTrue(app.navigationBars["Sleep History"].appears(within: 5))
    }

    func testAppHandlesLinksWhileASheetIsOpen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        app.buttons["sjel.ios.settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].appears(within: 5))
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://reflect/checkin")))
        XCTAssertTrue(app.navigationBars["Check-In"].appears(within: 10), "A link must replace the open sheet")
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://vault")))
        XCTAssertTrue(app.navigationBars["Check-In"].disappears(within: 10), "A link to a page must close the sheet")
        XCTAssertTrue(app.navigationBars["Library"].exists)
        // The page stayed empty when the link pushed it while the sheet closed.
        for (link, title) in [("soundscape", "Sound"), ("transit", "Travel"), ("homelab", "Homelab")] {
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://\(link)")))
            XCTAssertTrue(app.navigationBars[title].appears(within: 10))
        }
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://soundscape/sleep")))
        XCTAssertTrue(app.buttons["soundscape.library.open"].appears(within: 10))
    }

    /// A link replaces the open sheet. Typed text and the chosen emotions must come back, and Cancel must discard them.
    func testLinkKeepsAnUnsavedNoteAndCancelDiscardsIt() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        let forms: [(item: String, title: String, field: XCUIElement)] = [
            ("Note", "Quick Capture", app.textViews.firstMatch),
            ("Check-in", "Check-In", app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'checkIn.note'")).firstMatch),
        ]
        for form in forms {
            let bar = app.navigationBars[form.title]
            func open() {
                let capture = app.buttons["sjel.ios.capture"].firstMatch
                XCTAssertTrue(capture.appears(within: 10))
                capture.tap()
                app.buttons[form.item].firstMatch.tap()
                XCTAssertTrue(bar.appears(within: 5))
                for _ in 0..<3 where !form.field.isHittable { app.swipeUp() }
            }
            let isCheckIn = form.item == "Check-in", emotion = app.buttons["Calm"].firstMatch
            open()
            if isCheckIn {
                XCTAssertFalse(emotion.isSelected)
                emotion.tap()
                for _ in 0..<3 where !form.field.isHittable { app.swipeUp() }
            }
            form.field.tap()
            form.field.typeText("Plum")
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://homelab")))
            XCTAssertTrue(app.navigationBars["Homelab"].appears(within: 10))
            app.navigationBars["Homelab"].buttons["Done"].tap()
            XCTAssertTrue(app.navigationBars["Homelab"].disappears(within: 5))
            open()
            XCTAssertEqual(form.field.value as? String, "Plum", "\(form.title) must keep the unsaved text")
            if isCheckIn { XCTAssertTrue(emotion.isSelected, "A link must keep the chosen emotions") }
            bar.buttons["Cancel"].tap()
            XCTAssertTrue(bar.disappears(within: 5))
            open()
            XCTAssertNotEqual(form.field.value as? String, "Plum", "Cancel must discard the text")
            if isCheckIn { XCTAssertFalse(emotion.isSelected, "Cancel must discard the chosen emotions") }
            bar.buttons["Cancel"].tap()
            XCTAssertTrue(bar.disappears(within: 5))
        }
    }

    func testExploreReviewsAndUndoesFilmLinks() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "map"]
        app.launch()
        XCTAssertTrue(app.buttons["sjel.explore.trip"].firstMatch.appears(within: 10))
        app.buttons["sjel.explore.options"].tap()
        app.buttons["Review Film Links (1)"].firstMatch.tap()
        app.buttons["sjel.explore.film"].firstMatch.tap()
        app.buttons["sjel.explore.links"].tap()
        let add = app.buttons["Link Salt Pier"].firstMatch
        XCTAssertTrue(add.appears(within: 5))
        capture("Explore suggestions")
        app.buttons["Link Green Hill"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Unlink Green Hill"].firstMatch.appears(within: 5))
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Link Green Hill"].firstMatch.appears(within: 5))
        add.tap()
        let remove = app.buttons["Unlink Salt Pier"].firstMatch
        XCTAssertTrue(remove.appears(within: 5))
        capture("Explore linked film")
        remove.tap()
        XCTAssertTrue(add.appears(within: 5))
        app.buttons["Undo"].firstMatch.tap()
        XCTAssertTrue(remove.appears(within: 5))
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sjel.explore.place"].firstMatch.appears(within: 5))
        XCTAssertTrue(app.buttons["sjel.explore.place"].firstMatch.label.contains("Salt Pier"))
    }

    func testATrackedTripSurvivesARelaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "transit"]
        app.launch()
        let track = app.buttons["Track Trip"].firstMatch
        XCTAssertTrue(track.appears(within: 10))
        capture("Travel with a booked leg")
        track.tap()
        XCTAssertTrue(app.buttons["Stop"].appears(within: 5))
        XCTAssertFalse(app.buttons["Arrived"].exists, "The train has not left yet")
        XCTAssertTrue(app.staticTexts["+5 min · Gl. 4"].appears(within: 5))
        capture("Travel while tracking")
        let wake = app.buttons["Wake me before arrival"].firstMatch
        XCTAssertTrue(wake.appears(within: 5))
        for _ in 0..<3 where !wake.isHittable { app.swipeUp() }
        wake.tap()
        XCTAssertTrue(app.navigationBars["Headphone Alarm"].appears(within: 5))
        let legs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'alarm.leg.'"))
        XCTAssertEqual(legs.count, 1)
        XCTAssertTrue(app.staticTexts["soundscape.alarm.noTimer"].exists)
        capture("Tracked leg before confirming the alarm")
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"]
        app.launch()
        let stop = app.buttons["Stop"].firstMatch
        XCTAssertTrue(stop.appears(within: 10), "A relaunch must go on with the trip")
        capture("Travel while tracking at accessibility XXL")
        for _ in 0..<4 where !stop.isHittable { app.swipeUp() }
        stop.tap()
        XCTAssertTrue(stop.disappears(within: 5))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["Travel"].appears(within: 10))
        XCTAssertFalse(stop.appears(within: 2), "A stopped trip must stay stopped")
    }

    /// Moves one item to a new room and takes it back.
    func testGearMovesAnItemToARoomAndUndoes() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        app.tabBars.firstMatch.buttons["Library"].tap()
        openLibrary(app, "gear", "Gear")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "All Gear")).firstMatch.tap()
        let noRoom = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "No Room")).firstMatch
        XCTAssertTrue(noRoom.appears(within: 10), "The lamp has no room yet")
        capture("Gear")

        app.buttons["sjel.gear.select"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Desk Lamp")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["1 selected"].appears(within: 5))
        XCTAssertFalse(app.buttons["sjel.gear.move"].isEnabled, "Nothing to move before a choice")
        app.buttons["sjel.gear.move.room"].tap()
        app.buttons["New Room…"].tap()
        app.textFields["Name"].tap()
        app.textFields["Name"].typeText("Office")
        app.buttons["Use"].tap()
        capture("Gear selection")
        app.buttons["sjel.gear.move"].tap()

        let undo = app.buttons["sjel.gear.undoMove"]
        XCTAssertTrue(undo.appears(within: 5))
        XCTAssertTrue(noRoom.disappears(within: 5), "The lamp is in the office now")
        undo.tap()
        XCTAssertTrue(noRoom.appears(within: 5), "Undo takes the room away again")
    }

    private func capturePhotos(_ app: XCUIApplication, count: Int, after earlier: Int = 0) {
        let shutter = app.buttons["capture.shutter"]
        XCTAssertTrue(shutter.appears(within: 10))
        for number in earlier + 1...earlier + count {
            shutter.tap()
            let review = app.buttons["Review \(number) photo\(number == 1 ? "" : "s")"]
            XCTAssertTrue(review.appears(within: 5), "photo \(number) must be in the tray")
        }
    }

    private func openCapture(_ app: XCUIApplication) {
        app.buttons["sjel.ios.capture"].firstMatch.tap()
        app.buttons["Photo & Scan"].firstMatch.tap()
    }

    /// Photos without a name, over a restart, into the fixture vault. The photos and the results are invented (`CaptureFixture`).
    func testPhotosGoThroughTheTrayIntoTheVault() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-lidar"]
        app.launch()
        XCTAssertTrue(app.buttons["sjel.ios.capture"].firstMatch.appears(within: 10))
        openCapture(app)
        capturePhotos(app, count: 1)
        capture("capture")
        for mode in ["Scan Room", "3D Item"] { XCTAssertTrue(app.buttons[mode].exists, "a phone with LiDAR must offer \(mode)") }
        capturePhotos(app, count: 5, after: 1)

        app.launchArguments = ["--ui-testing", "--ui-keep-drafts"]
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["sjel.ios.capture"].firstMatch.appears(within: 10))
        openCapture(app)
        let review = app.buttons["Review 6 photos"]
        XCTAssertTrue(review.appears(within: 10), "the tray must survive a restart")
        review.tap()
        XCTAssertTrue(app.staticTexts["Not Recognized (1)"].appears(within: 10))
        capture("review")

        // The lamp could be the desk lamp of the fixture vault.
        app.buttons["New Item"].firstMatch.tap()
        app.buttons["capture.place.choose"].tap()
        XCTAssertTrue(app.navigationBars["Room and Shelf for 6"].appears(within: 5))
        let room = app.textFields["Another room"]
        room.tap()
        room.typeText("Kitchen")
        capture("place")
        app.buttons["capture.place.apply"].tap()

        let split = app.buttons["Split into Items…"].firstMatch
        for _ in 0..<4 where !split.isHittable { app.swipeUp() }
        split.tap()
        XCTAssertTrue(app.buttons["Split 4"].appears(within: 5))
        capture("split")
        app.buttons["Split 4"].tap()
        XCTAssertTrue(app.navigationBars["Split into Items"].disappears(within: 5))
        capture("review-after-split")

        // The button counts only the photos that Sjel has looked at, so the parts of the shelf join one by one.
        let save = app.buttons["Save All 10"]
        XCTAssertTrue(save.appears(within: 10), "Expected 6 photos and 4 parts, not \(app.buttons["capture.saveAll"].label)")
        save.tap()
        let notice = app.descendants(matching: .any)["capture.notice"].firstMatch
        XCTAssertTrue(notice.appears(within: 20))
        capture("saved")
        XCTAssertTrue(app.staticTexts["Saved: 9 new items and 1 document in the inbox."].exists, app.debugDescription)
    }
}
