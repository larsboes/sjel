import XCTest

@MainActor
final class SjelIOSUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testLargeTextLibraryOpensNightPlanWithoutArmingIt() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "soundscape", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"]
        app.launch()
        let player = app.buttons["soundscape.home.open"].firstMatch
        XCTAssertTrue(player.appears(within: 10))
        player.tap()
        let library = app.buttons["soundscape.library.open"]
        XCTAssertTrue(library.appears(within: 5))
        let previous = library.label
        capture("Listen page at accessibility XXL")
        library.tap()
        app.buttons["soundscape.library.close"].tap()
        XCTAssertTrue(library.appears(within: 5))
        XCTAssertEqual(library.label, previous)
        library.tap()
        let bowls = app.buttons["soundscape.night.resonantBowls"]
        let list = app.scrollViews.firstMatch
        for _ in 0..<12 where !bowls.isHittable { list.swipeUp() }
        XCTAssertTrue(bowls.isHittable)
        bowls.tap()
        XCTAssertTrue(library.appears(within: 5))
        XCTAssertTrue(library.label.contains("Sleep"))
        let start = app.buttons["Start Night"]
        XCTAssertTrue(start.appears(within: 5))
        app.buttons["soundscape.sleep.edit"].tap()
        let done = app.buttons["soundscape.settings.close"]
        XCTAssertTrue(done.appears(within: 5))
        XCTAssertTrue(app.descendants(matching: .any)["soundscape.sleep.kind"].appears(within: 5))
        capture("Sleep plan at accessibility XXL")
        done.tap()
        XCTAssertTrue(start.appears(within: 5))
    }

    func testSoundSettingsAndAlarmDoNotStartPlaybackOrArmTimer() {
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
    }

    func testAnOwnSoundIsMixedSavedGivenASceneAndDeleted() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "soundscape"]
        app.launch()
        let home = app.buttons["soundscape.home.open"].firstMatch
        XCTAssertTrue(home.appears(within: 10))
        home.tap()
        let library = app.buttons["soundscape.library.open"]
        XCTAssertTrue(library.appears(within: 5))
        library.tap()
        let new = app.buttons["soundscape.own.new"]
        for _ in 0..<4 where !new.isHittable { app.scrollViews.firstMatch.swipeUp() }
        new.tap()

        let save = app.buttons["soundscape.own.showSave"]
        XCTAssertTrue(save.appears(within: 5), "A new sound opens with its mixer")
        capture("Mixer of a new sound")
        for _ in 0..<4 where !save.isHittable { app.scrollViews.firstMatch.swipeUp() }
        save.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.appears(within: 5))
        name.typeText("Evening")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(save.disappears(within: 5), "A saved sound has nothing more to save")

        let done = app.buttons["soundscape.settings.close"]
        done.tap()
        defer { XCUIDevice.shared.appearance = .light }
        for (scene, appearance) in [("flow", XCUIDevice.Appearance.dark), ("arcs", .light), ("rings", .dark), ("drift", .light)] {
            XCUIDevice.shared.appearance = appearance
            let open = app.buttons["soundscape.settings.scene"]
            XCTAssertTrue(open.appears(within: 5))
            open.tap()
            let tile = app.buttons["soundscape.scene.\(scene)"]
            XCTAssertTrue(tile.appears(within: 5))
            tile.tap()
            XCTAssertTrue(tile.isSelected)
            if scene == "flow" { capture("Scenes") }
            done.tap()
            XCTAssertTrue(open.appears(within: 5))
            capture("Player with \(scene)")
        }
        XCTAssertTrue(library.label.contains("Evening"), library.label)
        XCTAssertEqual(app.buttons["soundscape.playPause"].label, "Play soundscape")

        library.tap()
        let options = app.buttons["Options for Evening"].firstMatch
        for _ in 0..<4 where !options.isHittable { app.scrollViews.firstMatch.swipeUp() }
        capture("Own sounds in the library")
        options.tap()
        app.buttons["Delete…"].firstMatch.tap()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.appears(within: 5))
        delete.tap()
        XCTAssertTrue(options.disappears(within: 5))
    }

    /// `SyncPeerFixture` plays as a Mac with Focus on and a short night. The phone reads it
    /// through the real `SjelSync` path in the fixture vault.
    private func launchWithSyncPeer(tab: String, _ more: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-sync-peer", "--open-tab", tab] + more
        app.launch()
        return app
    }

    func testSyncShowsPeerPlayingOnThePlayer() {
        let app = launchWithSyncPeer(tab: "soundscape")
        let home = app.buttons["soundscape.home.open"].firstMatch
        XCTAssertTrue(home.appears(within: 10))
        home.tap()
        let line = app.descendants(matching: .any)["soundscape.elsewhere"]
        XCTAssertTrue(line.appears(within: 10))
        XCTAssertTrue(line.label.contains("Focus playing on Mac"), line.label)
        capture("Player with the Mac playing elsewhere")
    }

    func testSyncedShortNightShowsRecoveryOnToday() {
        // `MomentComposer.recovery` shows only from 05:00 to 18:00, so the test sets the time.
        let app = launchWithSyncPeer(tab: "today", "--ui-today-at", "09:41")
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "Short night")).firstMatch
        XCTAssertTrue(card.appears(within: 10))
        capture("Today after a short night synced from the Mac")
    }

    func testHomelabShowsTheMadeUpNodeOnly() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        let tile = app.buttons["sjel.today.homelab"].firstMatch
        XCTAssertTrue(tile.appears(within: 10))
        tile.tap()
        let homelab = app.buttons["sjel.ios.homelab"]
        XCTAssertTrue(homelab.appears(within: 5))
        homelab.tap()
        let node = app.buttons["sjel.machine.example-node"].firstMatch
        XCTAssertTrue(node.appears(within: 10), "Expected the node from HomelabFixture")
        for _ in 0..<4 where !node.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(app.buttons["sjel.machine.example-pc"].firstMatch.label.contains("Off"), "An on-demand machine is off, not broken")
        node.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '1 service running'")).firstMatch.appears(within: 5))
        let machines = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'sjel.machine.'"))
        XCTAssertEqual(machines.count, 3, "A UI test must not know a real node")
        capture("Homelab with a made-up node")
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

    /// A screen moves from More Screens into the Library and back.
    func testAScreenMovesIntoTheLibraryAndBack() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "vault"]
        app.launch()
        let row = app.buttons["sjel.library.outfits"].firstMatch, more = app.buttons["sjel.library.more"].firstMatch
        XCTAssertTrue(more.appears(within: 10))
        XCTAssertFalse(row.exists)
        func turn(_ value: String) {
            app.reach(more)
            more.tap()
            XCTAssertTrue(app.navigationBars["More Screens"].appears(within: 5))
            capture("More Screens \(value)")
            app.buttons["sjel.screens.choose"].tap()
            let toggle = app.switches["sjel.screens.outfits"].firstMatch
            XCTAssertTrue(toggle.appears(within: 5))
            app.reach(toggle)
            toggle.switches.firstMatch.tap()
            XCTAssertEqual(toggle.value as? String, value)
            capture("Choose Screens \(value)")
            app.navigationBars["Choose Screens"].buttons.firstMatch.tap()
        }
        turn("1")
        XCTAssertTrue(row.appears(within: 5))
        capture("Library with Outfits")
        turn("0")
        XCTAssertTrue(row.disappears(within: 5))
    }

    private func openLibrary(_ app: XCUIApplication, _ page: String, _ title: String) {
        app.openLibraryPage(page)
        XCTAssertTrue(app.navigationBars[title].appears(within: 5), "\(title) must open")
    }

    func testSearchOpensTheFlatAndBackLeadsThroughRooms() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        let tab = app.buttons["Search"].firstMatch
        XCTAssertTrue(tab.appears(within: 10))
        tab.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.appears(within: 5))
        field.tap()
        field.typeText("fixture")
        let flat = app.buttons["sjel.search.flat"].firstMatch
        XCTAssertTrue(flat.appears(within: 5))
        capture("Find a flat")
        flat.tap()
        let hub = app.navigationBars["Fixture-Flat"]
        XCTAssertTrue(hub.appears(within: 5))
        hub.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Rooms"].appears(within: 5))
        app.navigationBars["Rooms"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Library"].appears(within: 5))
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

    func testSearchFindsAPageAndAnItem() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        let tab = app.buttons["Search"].firstMatch
        XCTAssertTrue(tab.appears(within: 10))
        tab.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.appears(within: 5))
        XCTAssertTrue(app.buttons["sjel.search.Calendar"].firstMatch.appears(within: 5), "Pages show before the first letter")
        capture("Search")
        field.tap()
        field.typeText("lamp")
        let lamp = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Desk Lamp")).firstMatch
        XCTAssertTrue(lamp.appears(within: 5))
        XCTAssertFalse(app.buttons["sjel.search.Calendar"].exists)
        capture("Search for an item")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4) + "room")
        app.buttons["sjel.search.Rooms"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Rooms"].appears(within: 5))
    }

    /// Every link that a widget, control, Live Activity, notification or the Mac opens on the phone.
    func testEverySjelLinkOpensItsPlace() throws {
        let places: [(link: String, title: String)] = [
            ("soundscape", "Sound"),
            ("today", "Today"),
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

    /// The page stayed empty when the link pushed it while the sheet closed.
    func testTheSleepLinkDrawsItsPageFromAnOpenSheet() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        for (link, title) in [("soundscape", "Sound"), ("transit", "Travel"), ("homelab", "Homelab")] {
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://\(link)")))
            XCTAssertTrue(app.navigationBars[title].appears(within: 10))
        }
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://soundscape/sleep")))
        XCTAssertTrue(app.buttons["soundscape.library.open"].appears(within: 10))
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
    }

    /// A link replaces the open sheet. Typed text must come back, and Cancel must discard it.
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
            open()
            form.field.tap()
            form.field.typeText("Plum")
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://homelab")))
            XCTAssertTrue(app.navigationBars["Homelab"].appears(within: 10))
            app.navigationBars["Homelab"].buttons["Done"].tap()
            XCTAssertTrue(app.navigationBars["Homelab"].disappears(within: 5))
            open()
            XCTAssertEqual(form.field.value as? String, "Plum", "\(form.title) must keep the unsaved text")
            bar.buttons["Cancel"].tap()
            XCTAssertTrue(bar.disappears(within: 5))
            open()
            XCTAssertNotEqual(form.field.value as? String, "Plum", "Cancel must discard the text")
            bar.buttons["Cancel"].tap()
            XCTAssertTrue(bar.disappears(within: 5))
        }
    }

    /// The check-in choices also survive a link. The capture tray survives a restart, which its own test checks.
    func testLinkKeepsTheCheckInChoices() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        func open(_ item: String, _ title: String) -> XCUIElement {
            let capture = app.buttons["sjel.ios.capture"].firstMatch
            XCTAssertTrue(capture.appears(within: 10))
            capture.tap()
            XCTAssertTrue(app.buttons[item].firstMatch.appears(within: 5))
            app.buttons[item].firstMatch.tap()
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.appears(within: 5))
            return bar
        }
        func interrupt() throws {
            // `app.open` restarts the app. The system opens the link in the running app, as a widget does.
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://homelab")))
            XCTAssertTrue(app.navigationBars["Homelab"].appears(within: 10))
            app.navigationBars["Homelab"].buttons["Done"].tap()
            XCTAssertTrue(app.navigationBars["Homelab"].disappears(within: 5))
        }
        var bar = open("Check-in", "Check-In")
        let emotion = app.buttons["Calm"].firstMatch
        XCTAssertFalse(emotion.isSelected)
        emotion.tap()
        XCTAssertTrue(emotion.isSelected)
        try interrupt()
        bar = open("Check-in", "Check-In")
        XCTAssertTrue(emotion.isSelected, "A link must keep the chosen emotions")
        bar.buttons["Cancel"].tap()
        XCTAssertTrue(bar.disappears(within: 5))
        _ = open("Check-in", "Check-In")
        XCTAssertFalse(emotion.isSelected, "Cancel must discard the chosen emotions")
    }

    func testExploreConnectsTripsPlacesAndFilms() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "map"]
        app.launch()
        let trip = app.buttons["sjel.explore.trip"].firstMatch
        XCTAssertTrue(trip.appears(within: 10))
        XCTAssertTrue(app.maps.firstMatch.appears(within: 5))
        capture("Explore map")
        trip.tap()
        let title = app.staticTexts["sjel.explore.title"]
        XCTAssertTrue(title.appears(within: 5))
        XCTAssertEqual(title.label, "Salt Coast")
        capture("Explore trip")
        app.buttons["sjel.explore.view"].tap()
        let pier = app.buttons["sjel.explore.place"].firstMatch
        XCTAssertTrue(pier.label.contains("Salt Pier"))
        pier.tap()
        XCTAssertEqual(title.label, "Salt Pier")
        app.buttons["Previous Record"].tap()
        let film = app.buttons["sjel.explore.film"].firstMatch
        XCTAssertTrue(film.appears(within: 5))
        film.tap()
        XCTAssertTrue(app.buttons["Choose Movie in Files"].appears(within: 5))
        capture("Explore film")
        app.buttons["Close Record"].tap()
        app.buttons["sjel.map.layer.people"].tap()
        let person = app.buttons["sjel.explore.person"].firstMatch
        XCTAssertTrue(person.appears(within: 5))
        person.tap()
        XCTAssertEqual(title.label, "Avery")
        app.buttons["Close Record"].tap()
        app.buttons["sjel.map.layer.people"].tap()
        XCTAssertTrue(person.disappears(within: 5))
        XCTAssertFalse(title.exists)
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

    func testExploreOpensTheSavedMapOffline() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "map", "--ui-today", "offline"]
        app.launch()
        XCTAssertTrue(app.maps.firstMatch.appears(within: 10))
        XCTAssertTrue(app.staticTexts["sjel.answer.age"].firstMatch.appears(within: 5))
        XCTAssertTrue(app.buttons["sjel.explore.trip"].firstMatch.exists)
        capture("Explore offline")
        app.buttons["sjel.explore.trip"].firstMatch.tap()
        app.buttons["sjel.explore.links"].tap()
        XCTAssertTrue(app.staticTexts["Refresh online to change links."].firstMatch.appears(within: 5))
        XCTAssertFalse(app.buttons["Unlink After the tide"].exists)
    }

    func testTravelOpensTheNextTripWithItsStopsAndMap() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "transit"]
        app.launch()
        let trip = app.buttons["sjel.travel.trip"].firstMatch
        XCTAssertTrue(trip.appears(within: 10))
        XCTAssertTrue(trip.label.contains("In 5 days"), trip.label)
        trip.tap()
        XCTAssertTrue(app.buttons["Directions to Harbour Hotel"].appears(within: 5))
        XCTAssertTrue(app.buttons["Directions to Old Town Walls"].exists)
        XCTAssertLessThan(app.buttons["Directions to Old Town Walls"].frame.minY, app.buttons["Directions to Lighthouse Café"].frame.minY)
        capture("trip")
        app.buttons["sjel.trip.map"].firstMatch.tap()
        XCTAssertTrue(app.maps.firstMatch.appears(within: 10))
        capture("trip-map")
    }

    func testAStopMovesToAnotherDayAndBack() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "transit", "--sample-trip", "running"]
        app.launch()
        let market = app.staticTexts["Fish Market"].firstMatch
        XCTAssertTrue(market.appears(within: 10))
        for _ in 0..<6 where !market.isHittable { app.swipeUp(velocity: .slow) }
        market.press(forDuration: 1.2)
        let move = app.buttons["Move to"].firstMatch
        XCTAssertTrue(move.appears(within: 5))
        move.tap()
        let island = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'Island'")).firstMatch
        XCTAssertTrue(island.appears(within: 5))
        capture("trip-move")
        island.tap()
        let undo = app.buttons["sjel.trip.undo"].firstMatch
        XCTAssertTrue(undo.appears(within: 10))
        XCTAssertFalse(app.buttons["Directions to Fish Market"].exists)
        for _ in 0..<6 where !undo.isHittable { app.swipeDown(velocity: .slow) }
        capture("trip-moved")
        undo.tap()
        XCTAssertTrue(app.buttons["Directions to Fish Market"].firstMatch.appears(within: 10))
        XCTAssertFalse(undo.exists)
    }

    func testTravelShowsTheHomelabTripAlsoWithoutAConnection() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "transit", "--sample-trip", "running"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Next · IC 520"].appears(within: 10) || app.staticTexts["Next · Island ferry"].exists)
        XCTAssertFalse(app.staticTexts["Sample Coast"].exists, "The plan in the vault must not show beside the one of the homelab")
        XCTAssertFalse(app.descendants(matching: .any)["sjel.travel.age"].exists)
        let hotel = app.buttons["Directions to Harbour Hotel"], market = app.buttons["Directions to Fish Market"]
        XCTAssertTrue(hotel.exists && market.exists)
        XCTAssertGreaterThan(hotel.frame.minY, market.frame.minY, "The stay of the night ends the day")
        capture("homelab-trip")
        app.terminate()
        app.launchArguments = ["--ui-testing", "--open-tab", "transit", "--sample-trip", "offline"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Salt Coast"].appears(within: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved yesterday'")).firstMatch.appears(within: 5))
        // The packing list is in the saved copy, so it opens without the homelab.
        let packing = app.buttons["sjel.trip.packing"].firstMatch
        XCTAssertTrue(packing.appears(within: 5))
        XCTAssertTrue(packing.label.contains("3 of 6 packed"))
        for _ in 0..<6 where !packing.isHittable { app.swipeUp(velocity: .slow) }
        packing.tap()
        let open = app.descendants(matching: .any)["4 × Merino Socks, not packed"].firstMatch, packed = app.descendants(matching: .any)["Rain Jacket, packed"].firstMatch
        for _ in 0..<4 where !open.exists || !open.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(open.appears(within: 5))
        XCTAssertFalse(packed.exists, "Packed lines stay out of the way")
        app.reach(app.buttons["sjel.trip.packing.packed"])
        app.buttons["sjel.trip.packing.packed"].tap()
        XCTAssertTrue(packed.appears(within: 5))
        capture("trip-packing")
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

    func testEditAnExistingCheckIn() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-check-in", "--open-tab", "reflect"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Reflect"].appears(within: 10))
        let actions = app.buttons["Check-in actions"].firstMatch
        XCTAssertTrue(actions.appears(within: 8))
        for _ in 0..<4 where !actions.isHittable { app.swipeUp() }
        actions.tap()
        app.buttons["Edit Check-in"].firstMatch.tap()
        let editor = app.navigationBars["Edit Check-In"]
        XCTAssertTrue(editor.appears(within: 5))
        app.buttons["Calm"].firstMatch.tap()
        capture("Edit check-in")
        editor.buttons["Save"].tap()
        XCTAssertTrue(editor.disappears(within: 5))
        XCTAssertTrue(app.staticTexts["You felt Calm"].firstMatch.appears(within: 5))
        XCTAssertTrue(app.staticTexts["Sample walk"].firstMatch.exists)
        capture("Reflect after correction")
    }

    func testVaultAndReflectPagesForReview() {
        for size in ["UICTContentSizeCategoryL", "UICTContentSizeCategoryAccessibilityXXL"] {
            let app = XCUIApplication()
            app.launchArguments = ["--ui-testing", "--open-tab", "vault", "-UIPreferredContentSizeCategoryName", size]
            app.launch()
            XCTAssertTrue(app.navigationBars["Library"].appears(within: 10))
            capture("Library \(size)")
            for (page, title) in [("inbox", "Inbox"), ("rooms", "Rooms"), ("gear", "Gear")] {
                openLibrary(app, page, title)
                capture("Library \(title) \(size)")
                app.navigationBars[title].buttons.firstMatch.tap()
            }
            openLibrary(app, "reflect", "Reflect")
            capture("Reflect \(size)")
            for page in ["Study", "Insights"] {
                app.segmentedControls.firstMatch.buttons[page].tap()
                capture("Reflect \(page) \(size)")
            }
        }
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

    /// Ticks an item in the packing list, then turns it into a wish.
    func testGearPacksAnItemAndMovesItToTheWishlist() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        app.tabBars.firstMatch.buttons["Library"].tap()
        openLibrary(app, "gear", "Gear")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "All Gear")).firstMatch.tap()
        app.buttons["Packing"].firstMatch.tap()
        let summary = app.staticTexts["sjel.packing.summary"]
        XCTAssertTrue(summary.appears(within: 10))
        XCTAssertTrue(summary.label.hasPrefix("0 of 1 packed"), summary.label)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Desk Lamp")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "1 of 1 packed")).firstMatch.appears(within: 5))
        capture("Packing")

        app.buttons["Edit Desk Lamp"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Status")).firstMatch.tap()
        // The screen behind the sheet has a Wishlist button too. The menu is a collection view.
        app.collectionViews.buttons["Wishlist"].firstMatch.tap()
        capture("Gear details")
        app.buttons["sjel.gear.saveDetails"].tap()
        XCTAssertTrue(app.staticTexts["Nothing to Pack"].appears(within: 5))
        app.segmentedControls.firstMatch.buttons["Wishlist"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Desk Lamp")).firstMatch.appears(within: 5))
        capture("Wishlist")
    }

    func testMacOnlyLinkKeepsTheCurrentTab() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "vault"]
        app.launch()
        XCTAssertTrue(app.navigationBars["Library"].appears(within: 10))
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "sjel://photos")))
        XCTAssertTrue(app.navigationBars["Library"].appears(within: 10))
    }

    func testCaptureMenuOpensEachForm() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        for tab in ["Today", "Library"] {
            app.tabBars.firstMatch.buttons[tab].tap()
            let menu = app.buttons["sjel.ios.capture"].firstMatch
            for (item, title) in [("Note", "Quick Capture"), ("Photo & Scan", "Photo & Scan"), ("Import Ticket", "Import Ticket"), ("Check-in", "Check-In")] {
                XCTAssertTrue(menu.appears(within: 10))
                menu.tap()
                // Dictate would ask for the microphone, so the test only checks that it is offered.
                XCTAssertTrue(app.buttons["Dictate"].appears(within: 5))
                app.buttons[item].firstMatch.tap()
                let bar = app.navigationBars[title]
                XCTAssertTrue(bar.appears(within: 5), "\(item) must open \(title)")
                if tab == "Today" { capture("Form \(title)") }
                bar.buttons[item == "Photo & Scan" ? "Close" : "Cancel"].tap()
                XCTAssertTrue(bar.disappears(within: 5))
            }
        }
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
        XCUIDevice.shared.appearance = .dark
        // The change is animated, and nothing in the element tree shows its end.
        _ = XCTWaiter.wait(for: [expectation(description: "dark")], timeout: 2)
        capture("review-dark")
        XCUIDevice.shared.appearance = .light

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

        let save = app.buttons["capture.saveAll"]
        XCTAssertTrue(save.appears(within: 10))
        XCTAssertEqual(save.label, "Save All 10")
        save.tap()
        let notice = app.descendants(matching: .any)["capture.notice"].firstMatch
        XCTAssertTrue(notice.appears(within: 20))
        capture("saved")
        XCTAssertTrue(app.staticTexts["Saved: 9 new items and 1 document in the inbox."].exists, app.debugDescription)
    }

    func testCaptureAtTheLargestTextSize() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--open-tab", "rooms", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let entry = app.buttons["sjel.vault.capture"].firstMatch
        XCTAssertTrue(entry.appears(within: 10))
        capture("xxxl-rooms")
        entry.tap()
        capturePhotos(app, count: 6)
        capture("xxxl-capture")
        XCTAssertFalse(app.buttons["Scan Room"].exists, "a phone without LiDAR must not offer a room scan")
        app.buttons["Review 6 photos"].tap()
        XCTAssertTrue(app.buttons["capture.save"].appears(within: 10))
        capture("xxxl-review")
        app.swipeUp()
        capture("xxxl-review-2")
        app.swipeUp()
        capture("xxxl-review-3")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Item: Navy Jacket' OR label BEGINSWITH 'Item: Acme'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Details"].appears(within: 5))
        capture("xxxl-details")
    }

    func testTodayReachesSettingsInboxSoundAndBike() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        app.buttons["sjel.ios.settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].appears(within: 5))
        capture("Settings")
        for (id, title) in [("calendars", "Calendars"), ("adaptivity", "Today"), ("screens", "Choose Screens")] {
            let link = app.buttons["sjel.settings.\(id)"].firstMatch
            XCTAssertTrue(title.hasSuffix(link.label), link.label)
            link.tap()
            let bar = app.navigationBars[title]
            XCTAssertTrue(bar.appears(within: 5))
            capture("Settings \(title)")
            bar.buttons.firstMatch.tap()
            XCTAssertTrue(app.navigationBars["Settings"].appears(within: 5))
        }
        for control in ["appearance", "vault", "health", "reminders", "homelabAlerts"] {
            let element = app.descendants(matching: .any)["sjel.settings.\(control)"].firstMatch
            for _ in 0..<4 where !element.exists { app.swipeUp() }
            XCTAssertTrue(element.exists, "Settings must offer \(control)")
        }
        app.navigationBars["Settings"].buttons["Done"].tap()
        app.buttons["sjel.today.inbox"].firstMatch.tap()
        app.buttons["sjel.today.inbox.all"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Inbox"].appears(within: 5))
        app.navigationBars["Inbox"].buttons.firstMatch.tap()
        app.tabBars.firstMatch.buttons["Sound"].tap()
        XCTAssertTrue(app.navigationBars["Sound"].appears(within: 5))
        capture("Sound")
        app.tabBars.firstMatch.buttons["Library"].tap()
        app.openLibraryPage("travel")
        app.buttons["sjel.travel.bike"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["VanMoof S3 / X3"].appears(within: 5))
        capture("Bike")
        XCUIDevice.shared.appearance = .dark
        defer { XCUIDevice.shared.appearance = .light }
        // The page fades into the dark colours.
        _ = XCTWaiter.wait(for: [expectation(description: "dark")], timeout: 1.5)
        capture("Bike dark")
    }
}
