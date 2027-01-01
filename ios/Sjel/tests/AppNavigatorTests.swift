import SjelKit
import SwiftUI
import XCTest
@testable import Sjel

@MainActor
final class AppNavigatorTests: XCTestCase {
    func testReadingStartsInMoreScreens() throws {
        let screen = try XCTUnwrap(LibraryScreen.all.first { $0.page == .web(.reading) })
        XCTAssertFalse(screen.isShownByDefault)
        XCTAssertTrue(screen.words.contains("GitHub"))
        XCTAssertEqual(SjelRoute.web(.reading).place, SjelPlace(tab: .library, page: .library(.web(.reading))))
    }

    func testReadingShareSheet() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let sheet = SharedItemSheet(text: "A faster formatter", link: URL(string: "https://github.com/example/format"), hour: 10, save: { _, _ in .saved }, close: {})
            let host = UIHostingController(rootView: sheet)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.isHidden = false
            host.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let shot = XCTAttachment(image: image)
            shot.name = style == .light ? "Reading light" : "Reading dark"
            shot.lifetime = .keepAlways
            add(shot)
        }
    }

    /// `SjelRoute.place` has no default case, so a new route does not compile without a place. This table says which one.
    func testEveryRouteLeadsToItsPlace() {
        XCTAssertEqual(SjelRoute(url: SjelRoute.capture.url)?.place, SjelPlace(sheet: .quick))
        let needs = SjelPlace(tab: .today, page: .todayList(.needs))
        let places: [(SjelRoute, SjelPlace?)] = [
            (.today, SjelPlace(tab: .today)),
            (.calendar, SjelPlace(tab: .today, page: .todayList(.calendar))),
            (.decision("x"), needs),
            (.soundscape, SjelPlace(tab: .soundscape)),
            (.sleep, SjelPlace(tab: .soundscape, page: .sleepPlan)),
            (.headphones, SjelPlace(tab: .soundscape, sheet: .headphoneAlarm)),
            (.reflect, SjelPlace(tab: .library, page: .library(.reflect))),
            (.reflectCheckIn, SjelPlace(tab: .library, page: .library(.reflect), sheet: .checkIn(nil))),
            (.vault, SjelPlace(tab: .library, page: .library(nil))),
            (.rooms, SjelPlace(tab: .library, page: .library(.rooms))),
            (.gear, SjelPlace(tab: .library, page: .library(.gear))),
            (.bike, SjelPlace(tab: .library, page: .library(.bike))),
            (.transit, SjelPlace(tab: .library, page: .library(.travel))),
            (.homelab, SjelPlace(sheet: .homelab)),
            (.web(.life), SjelPlace(tab: .library, page: .library(.web(.life)))),
            (.web(.board), SjelPlace(tab: .library, page: .library(.web(.board)))),
            (.webRecord(.places, "a"), SjelPlace(tab: .library, page: .library(.web(.places)))),
            (.task("a"), SjelPlace(tab: .today, page: .todayList(.tasks))),
            (.capture, SjelPlace(sheet: .quick)),
            (.event("a"), SjelPlace(tab: .library, page: .library(.events))),
            (.goal("a"), SjelPlace(tab: .library, page: .library(.goals))),
            (.outfits, SjelPlace(tab: .library, page: .library(.outfits))),
            (.map(record: "event:a"), SjelPlace(tab: .map)),
            (.mail, SjelPlace(tab: .today)),
            (.photos, nil),
            (.documents, nil),
            (.media(link: "https://example.com"), nil),
            (.package("zod"), nil),
            (.project("own/alpha"), SjelPlace(tab: .library, page: .library(.project("own/alpha")))),
            (.technology("uv"), SjelPlace(tab: .library, page: .library(.tool("uv")))),
            (.securityTarget("own/alpha"), SjelPlace(tab: .library, page: .library(.security))),
        ] + SjelRoute.MacSection.allCases.map { section in
            let place: SjelPlace? = switch section {
            case .needsYou: needs
            case .projects: SjelPlace(tab: .library, page: .library(.projects))
            case .security: SjelPlace(tab: .library, page: .library(.security))
            case .stack: SjelPlace(tab: .library, page: .library(.tools))
            default: nil
            }
            return (.mac(section), place)
        }
        for (route, place) in places { XCTAssertEqual(route.place, place, "\(route.url)") }
    }

    func testAPageClosesTheSheetAndASheetReplacesIt() {
        let navigator = AppNavigator()
        navigator.sheet = .settings
        navigator.open(.reflectCheckIn)
        XCTAssertEqual(navigator.tab, .library)
        XCTAssertEqual(navigator.libraryPath, [.reflect])
        XCTAssertEqual(navigator.sheet, .checkIn(nil))
        navigator.open(.homelab)
        XCTAssertEqual(navigator.libraryPath, [.reflect], "a sheet without a tab keeps the tab")
        XCTAssertEqual(navigator.sheet, .homelab)
        let stacks = navigator.stacks
        navigator.open(.gear)
        XCTAssertNotEqual(navigator.stacks[.library], stacks[.library], "SwiftUI does not push a page while the sheet closes")
        XCTAssertEqual(navigator.stacks[.soundscape], stacks[.soundscape], "the other tabs keep their state")
        XCTAssertNil(navigator.sheet)
        XCTAssertEqual(navigator.libraryPath, [.gear])
        XCTAssertEqual(navigator.handoffDestination, .vault)
        let closing = navigator.stacks
        navigator.open(.rooms)
        XCTAssertNotEqual(navigator.stacks, closing, "the sheet is still on its way out")
        navigator.sheetClosed()
        let kept = navigator.stacks
        navigator.open(.gear)
        navigator.open(.rooms)
        XCTAssertEqual(navigator.stacks, kept, "without a sheet each tab keeps its stack")
        XCTAssertEqual(navigator.handoffDestination, .rooms)
        navigator.open(.soundscape)
        XCTAssertEqual(navigator.libraryPath, [.rooms], "another tab leaves the Library where it was")
        navigator.open(.vault)
        XCTAssertEqual(navigator.libraryPath, [], "the vault link shows the list")
    }

    func testAMacPlaceChangesNothing() {
        let navigator = AppNavigator()
        navigator.tab = .library
        navigator.libraryPath = [.gear]
        navigator.sheet = .settings
        navigator.open(.photos)
        XCTAssertEqual(navigator.libraryPath, [.gear])
        XCTAssertEqual(navigator.sheet, .settings)
    }

    func testTheSearchFindsPagesByTheirWords() {
        XCTAssertEqual(SearchPlace.find("gear").first?.title, "Gear")
        XCTAssertEqual(SearchPlace.find("gallery").first?.place.page, .library(.gallery))
        XCTAssertEqual(SearchPlace.find("packing").map(\.title), ["Trip Planner", "Gear Gallery"])
        XCTAssertEqual(SearchPlace.find("films").first?.place.tab, .map)
        XCTAssertEqual(SearchPlace.find("ticket").map(\.title), ["Travel"])
        XCTAssertEqual(SearchPlace.find("check").first?.title, "Check-in")
        XCTAssertEqual(SearchPlace.find("jour stu").map(\.title), ["Journal and Study"])
        XCTAssertEqual(SearchPlace.find("3d rooms").first?.title, "Rooms in 3D")
        XCTAssertEqual(SearchPlace.find("splat").first?.title, "Rooms in 3D")
        XCTAssertEqual(SearchPlace.find("rooms").first?.title, "Rooms")
        XCTAssertTrue(SearchPlace.find("zzz").isEmpty)
        XCTAssertTrue(SearchPlace.find("?").isEmpty)
        XCTAssertFalse(SearchPlace.find("  ").isEmpty, "nothing typed shows the first pages")
        XCTAssertEqual(Set(SearchPlace.all.map(\.title)).count, SearchPlace.all.count)
    }

    func testFlatOpensAboveRoomsOnlyIfItStillExists() {
        let navigator = AppNavigator()
        let flats = ["West", "East"]
        navigator.openFlat("East", in: flats)
        XCTAssertEqual(navigator.tab, .library)
        XCTAssertEqual(navigator.libraryPath, [.rooms, .flat("East")])
        XCTAssertEqual(navigator.libraryPath.last?.id, "flat")
        XCTAssertEqual(navigator.handoffDestination, .rooms)
        navigator.openFlat("Former", in: flats)
        XCTAssertEqual(navigator.libraryPath, [.rooms])
        navigator.openFlat("East", in: [])
        XCTAssertEqual(navigator.libraryPath, [.rooms])
    }

    func testAProjectOpensAboveItsList() {
        let navigator = AppNavigator()
        navigator.open(.project("own/alpha"))
        XCTAssertEqual(navigator.libraryPath, [.projects, .project("own/alpha")])
        XCTAssertEqual(LibraryPage.project("own/alpha").id, "project", "The count of opened pages names no project")
        XCTAssertEqual(LibraryPage.map("project:own/alpha").id, "map")
        XCTAssertEqual(LibraryPage.tool("uv").id, "tool")
        XCTAssertEqual(LibraryPage.homelab.id, "homelab")
        XCTAssertEqual(LibraryPage.web(.life).id, "web-life")
    }

    func testLinksOpenAndClosePagesInsideATab() {
        let navigator = AppNavigator()
        navigator.open(.sleep)
        XCTAssertEqual(navigator.tab, .soundscape)
        XCTAssertEqual(navigator.soundscapePage, .sleep)
        XCTAssertEqual(navigator.soundPath, [.player])
        navigator.open(.calendar)
        XCTAssertEqual(navigator.tab, .today)
        XCTAssertEqual(navigator.todayPage, .calendar)
        navigator.open(.bike)
        XCTAssertEqual(navigator.libraryPath, [.travel, .bike])
        XCTAssertEqual(navigator.handoffDestination, .bike)
        navigator.open(.transit, keepsBikePage: true)
        XCTAssertEqual(navigator.libraryPath, [.travel, .bike], "a bell upload keeps the bike page")
        navigator.open(.gear, keepsBikePage: true)
        XCTAssertEqual(navigator.libraryPath, [.travel, .bike, .gear], "another page opens above it")
        navigator.open(.transit)
        XCTAssertEqual(navigator.libraryPath, [.travel])
        XCTAssertEqual(navigator.handoffDestination, .transit)
    }

    func testTheLibraryIsShortAndTheSearchKnowsEveryScreen() {
        XCTAssertEqual(Set(LibraryScreen.all.map(\.id)).count, LibraryScreen.all.count)
        XCTAssertLessThanOrEqual(LibraryScreen.all.filter(\.isShownByDefault).count, 12, "a new row must earn its place in the Library")
        for screen in LibraryScreen.all {
            XCTAssertTrue(SearchPlace.all.contains { $0.place.page == .library(screen.page) }, screen.title)
        }
        let areas = LibraryScreen.all.compactMap { if case .web(let area) = $0.page { area } else { nil } }
        XCTAssertEqual(Set(SjelWebArea.allCases).subtracting(areas), [.places, .world, .timeline, .hours], "Places is native and leads to its web page. The map is a tab. The timeline and the hours are views of the calendar page.")
    }
}
