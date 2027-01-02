import Foundation
import RoomsKit
import SjelKit
import Testing
@testable import Sjel

@MainActor
enum SjelNavigationTests {
    /// Every tool and Apps & Security tab maps to a page route that opens the same place again.
    @Test static func pageRoutesRoundTrip() {
        for tool in SjelTool.allCases where tool != .systemPermissions {
            for tab in AppInventoryView.Tab.allCases where tool == .appsInventory || tab == .actionQueue {
                let route = SjelRoute.page(tool: tool, tab: tab)
                let place = route.macPlace
                #expect(place.tool == tool, "\(tool) \(tab)")
                if tool == .appsInventory {
                    // Inventory tabs share one route; the window reopens the Inventory tab used last.
                    #expect(place.tab == (tab.isInventory ? nil : tab), "\(tab)")
                }
            }
        }
    }

    /// Settings is its own window, so its route is only the page behind it.
    @Test static func everyToolIsCompleteAndUnique() {
        let rows = SjelTool.allCases.map(\.info)
        #expect(Set(rows.map(\.name)).count == rows.count)
        #expect(Set(rows.map(\.route)).count == rows.count - 1, "only Settings shares the route of Today")
        #expect(SjelTool.systemPermissions.info.route == .today)
        #expect(SjelTool.allCases.filter { $0.info.group == nil } == [.today, .worldMap, .graph, .systemPermissions], "every other tool is in a group")
    }

    /// A rare tool stays out of the sidebar and the tabs until the owner turns it on. Its link still opens it.
    @Test static func aQuietToolShowsOnlyWhileItIsOpen() {
        #expect(!SjelTool.places.isShownByDefault && SjelTool.outfits.isShownByDefault && SjelTool.worldMap.isShownByDefault)
        #expect(SjelTool.gear.shownTabs(open: .gear).map(\.tool) == [.gear, .outfits, .wishlist])
        #expect(SjelTool.trip.shownTabs(open: .trip).map(\.tool) == [.trip, .planner])
        #expect(SjelTool.trip.shownTabs(open: .places).map(\.tool) == [.trip, .planner, .places], "an open tool shows its tab anyway")
        #expect(SjelTool.rooms.shownTabs(open: .rooms).map(\.tool) == [.rooms, .roomsWeb])
        #expect(SjelTool.finance.shownTabs(open: .finance).map(\.tool) == [.finance, .investments], "Investments has what the native page lacks")
        #expect(SjelTool.soundscape.shownTabs(open: .soundscape).isEmpty, "one tab needs no bar")
        #expect(SjelTool.allCases.filter { $0.isShownByDefault && $0.sidebarRow == $0 }.count == 18, "a new row must earn its place in the sidebar")
    }

    /// A page of the web app sits beside its native neighbour, and its link opens it there.
    @Test static func webPagesAreToolsOfTheirOwn() {
        for area in SjelWebArea.allCases {
            let place = SjelRoute.web(area).macPlace
            if [.life, .finance, .security, .packages, .mac, .world].contains(area) {
                #expect(place.tool.webArea == nil, "the Mac has its own \(area)")
            } else {
                #expect(place.tool.webArea == area, "\(area)")
            }
        }
        #expect(SjelTool.week.sidebarRow == .calendarReview && SjelTool.timeline.sidebarRow == .calendarReview && SjelTool.hours.sidebarRow == .calendarReview && SjelTool.roomsWeb.sidebarRow == .rooms && SjelTool.board.sidebarRow == .goals)
        #expect(SjelRoute.web(.world).macPlace == MacPlace(tool: .worldMap))
        #expect(SjelTool(rawValue: "web") == nil, "a saved Web selection opens Today")
    }

    /// `SjelWebArea.standIn` has no default case, so a new area does not compile without a decision. This table says which one.
    @Test static func nativeOnlyOpensTheNativeScreenOfEachWebPage() {
        let screens: [SjelWebArea: SjelRoute] = [
            .world: .map(record: nil), .tasks: .tasks, .life: .goals, .trips: .transit, .rooms: .rooms, .wishlist: .gear,
            .finance: .mac(.finance), .investments: .mac(.finance), .map: .mac(.stack), .security: .mac(.security), .packages: .mac(.projects), .mac: .mac(.services),
        ]
        for area in SjelWebArea.allCases {
            #expect(area.standIn == screens[area], "\(area)")
            #expect(SjelRoute.web(area).native == screens[area] ?? .web(area), "\(area)")
            if let screen = screens[area] { #expect(screen.macPlace.tool.webArea == nil, "\(area)") }
        }
        #expect(SjelRoute.webRecord(.world, "event:a").native == .map(record: "event:a") && SjelRoute.webRecord(.tasks, "a").native == .task("a"))
        #expect(SjelRoute.webRecord(.people, "a").native == .webRecord(.people, "a") && SjelRoute.gear.native == .gear)
    }

    private static func withChoice(_ work: @MainActor (ScreenChoice) throws -> Void) throws {
        let name = "sjel-screens-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try work(ScreenChoice(defaults: defaults))
    }

    @Test static func nativeOnlyLeavesTheWebPagesOutOfTheListsAndBringsThemBack() throws {
        try withChoice { choice in
            @MainActor func shown() -> [SjelTool] { SjelTool.allCases.filter { $0.isShown(choice) } }
            // The owner uses the web list of the tasks, not the native one with its row, and hides the travel row with its planner tab.
            SjelTool.tasks.show(true, choice)
            SjelTool.atlas.show(true, choice)
            SjelTool.techMap.show(true, choice)
            SjelTool.appsInventory.show(false, choice)
            SjelTool.trip.show(false, choice)
            let before = shown()
            #expect(before.contains(.graph) && before.contains(.techMap) && !before.contains(.appsInventory))

            choice.mix = .nativeOnly
            #expect(shown().allSatisfy { $0.webArea == nil } && shown().contains(.worldMap))
            #expect(shown().contains(.appsInventory), "the native screen shows for its web page")
            #expect(!shown().contains(.trip), "a tab of a hidden row was not in the lists")
            #expect(SjelTool.graph.isLeftOut(choice) && !SjelTool.worldMap.isLeftOut(choice))
            #expect(SjelTool.gear.shownTabs(open: .gear, choice).map(\.tool) == [.gear, .outfits])
            #expect(SjelTool.calendarReview.shownTabs(open: .calendarReview, choice).isEmpty)
            #expect(SjelTool.calendarReview.shownTabs(open: .hours, choice).map(\.tool) == [.calendarReview, .hours], "an open page has its tab")
            SjelTool.gear.show(false, choice)
            #expect(!shown().contains(.gear))

            choice.mix = .both
            #expect(shown() == before)
        }
    }

    @Test static func nativeOnlyReplacesTheOpenWebPage() throws {
        try withChoice { choice in
            let navigator = SjelNavigator(choice: choice)
            navigator.open(.gear)
            navigator.open(.web(.tasks))
            navigator.open(.web(.explore))
            choice.mix = .nativeOnly
            navigator.leaveWebPages(from: .web(.explore))
            #expect(navigator.current == .today, "no native screen shows the graph")
            navigator.goBack()
            navigator.goBack()
            #expect(navigator.current == .tasks)
            navigator.open(.web(.trips))
            #expect(navigator.current == .transit)
            navigator.open(.web(.trips), asWebPage: true)
            #expect(navigator.current.macPlace == MacPlace(tool: .planner), "Plan a Trip still works")
            navigator.open(.web(.people))
            #expect(navigator.current == .web(.people), "a link still opens a page without a native screen")

            // The window was not open yet, so the history knows nothing of its page.
            let closed = SjelNavigator(choice: choice)
            closed.leaveWebPages(from: .web(.map))
            #expect(closed.current.macPlace == MacPlace(tool: .appsInventory, tab: .stack))
            let native = SjelNavigator(choice: choice)
            native.leaveWebPages(from: .photos)
            #expect(native.current == .today && !native.opened, "a native page stays")

            choice.mix = .both
            navigator.open(.web(.tasks))
            #expect(navigator.current == .web(.tasks))
        }
    }

    @Test static func readingIsQuietAndThePaletteAcceptsOnePublicLink() {
        #expect(!SjelTool.reading.isShownByDefault)
        #expect(SjelTool.reading.info.route == .web(.reading))
        #expect(CommandPaletteView.readingLink("https://example.com/a?b=1")?.host() == "example.com")
        #expect(CommandPaletteView.readingLink("capture https://example.com") == nil)
        #expect(CommandPaletteView.readingLink("https://example.com https://example.org") == nil)
        #expect(CommandPaletteView.readingLink("https://example.com/?token=demo") == nil)
    }

    @Test static func radarLinksOnlyPrefillRepositoryDrafts() throws {
        let link = URL(string: "sjel://radar?url=https%3A%2F%2Fgithub.com%2Fsample%2Feditor")!
        let draft = try #require(AddRadarItemSheet.Prefill.readingLink(link) { [] })
        #expect(draft.tool == "editor" && draft.status == "watching")
        let saved = ToolingRadarItem(tool: "Editor", category: "Editor", status: "passed", replaces: "Text", brew: "", url: draft.url + "/", notes: "Keep my notes")
        let previous = try #require(AddRadarItemSheet.Prefill.readingLink(link) { [saved] })
        #expect(previous.status == saved.status && previous.notes == saved.notes)
        let other = URL(string: "sjel://radar?url=https://github.com/other/editor")!
        #expect(AddRadarItemSheet.Prefill.readingLink(other, existing: { [saved] })?.tool == "other/editor")
        for invalid in ["https://github.com.example/me/tool", "https://github.com/me/tool/issues", "https://github.com/a/..", "file:///tmp/test"] {
            #expect(AddRadarItemSheet.Prefill.readingLink(URL(string: "sjel://radar?url=" + invalid)!, existing: { [] }) == nil)
        }
    }

    /// The tab had the page of the goals before. What the owner saved about it still counts.
    @Test static func theBoardTabOpensTheBoard() {
        let tab = SjelTool.rowTabs[.goals]?.first { $0.title == "Board" }
        #expect(tab?.tool.webArea == .board)
        #expect(SjelTool(rawValue: "life") == .board && SjelTool.board.info.name == "web-life")
        #expect(SjelRoute.web(.life).macPlace == MacPlace(tool: .goals))
    }

    /// The map opens a place in its own tab, and Back returns to the map.
    @Test static func aRecordOfTheWebAppOpensInItsTool() {
        let navigator = SjelNavigator()
        navigator.record(page: .map(record: nil))
        navigator.open(.webRecord(.places, "a"))
        #expect(navigator.current.macPlace == MacPlace(tool: .places))
        navigator.record(page: .web(.places))
        #expect(navigator.current == .webRecord(.places, "a"), "the page of the record is already shown")
        navigator.goBack()
        #expect(navigator.current == .map(record: nil))
    }

    @Test static func mailOpensInThePlanGroup() throws {
        let route = try #require(SjelRoute(url: URL(string: "sjel://mail")!))
        #expect(route.macPlace == MacPlace(tool: .mail) && SjelTool.mail.info.group == .plan && SjelTool.mail.sidebarRow == .mail)
        let palette = SjelTool.mail.info.palette
        for query in ["mail", "gmail", "inbox", "archive"] {
            #expect(CommandPaletteView.fuzzyScore(query: query, title: palette.title ?? "", subtitle: palette.subtitle) > 0, "\(query)")
        }
    }

    @Test static func settingsIsSearchableByContent() {
        let info = SjelTool.systemPermissions.info
        for query in ["appearance", "today", "calendars", "keys", "permissions", "installed app"] {
            #expect(CommandPaletteView.fuzzyScore(query: query, title: info.title, subtitle: info.palette.subtitle) > 0, "\(query)")
        }
    }

    @Test static func noShortcutIsUsedTwice() {
        let labels = SjelShortcut.all.map(\.label)
        #expect(Set(labels).count == labels.count, "\(labels.sorted())")
        #expect(SjelShortcut.popOut.label == "⌘⌥S" && SjelShortcut.playPause.label == "⌃⌥P" && SjelTool.today.info.shortcut?.label == "⌘0")
    }

    /// What the iPhone and this Mac open for each other.
    @Test static func handoffOpensTheClosestTool() {
        let tools: [(SjelHandoff.Destination?, SjelTool)] = [
            (.today, .today), (.soundscape, .soundscape), (.rooms, .rooms), (.vault, .rooms), (.reflect, .today),
            (.calendar, .calendarReview), (.transit, .trip), (.photos, .photoReview), (.bike, .today), (nil, .today),
        ]
        for (destination, tool) in tools { #expect(SjelTool.tool(for: destination) == tool, "\(String(describing: destination))") }
        #expect(SjelTool.gear.info.handoff == .rooms)
        #expect(SjelTool.agents.info.handoff == .today)
    }

    @Test static func theFinanceLinkOpensFinanceAndBackReturns() throws {
        let navigator = SjelNavigator()
        navigator.record(page: .photos)
        navigator.open(try #require(SjelRoute(url: URL(string: "sjel://mac/finance")!)))
        #expect(navigator.current.macPlace == MacPlace(tool: .finance))
        navigator.goBack()
        #expect(navigator.current == .photos)
        navigator.goForward()
        #expect(navigator.current == .mac(.finance))
    }

    @Test static func detailRoutesOpenTheirPage() {
        #expect(SjelRoute.package("zod").macPlace == MacPlace(tool: .appsInventory, tab: .projects))
        #expect(SjelRoute.decision("finding:x").macPlace == MacPlace(tool: .appsInventory, tab: .actionQueue))
        #expect(SjelRoute.bike.macPlace == MacPlace(tool: .today), "iPhone-only routes open Today")
    }

    @Test static func backReturnsToTheSelectedTargetAndProject() throws {
        let navigator = SjelNavigator()
        navigator.record(page: .mac(.security))
        navigator.open(.securityTarget("own/alpha"))
        #expect(navigator.current.macPlace == MacPlace(tool: .appsInventory, tab: .security))
        navigator.record(page: .mac(.security))
        #expect(navigator.current == .securityTarget("own/alpha"), "the page of the target is already shown")
        navigator.open(try #require(SjelRoute(url: URL(string: "sjel://mac/projects/own/alpha")!)))
        #expect(navigator.current == .project("own/alpha"))
        #expect(navigator.current.macPlace == MacPlace(tool: .appsInventory, tab: .projects))
        navigator.goBack()
        #expect(navigator.current == .securityTarget("own/alpha"))
        navigator.goBack()
        #expect(navigator.current == .mac(.security))
        navigator.goForward()
        #expect(navigator.current == .securityTarget("own/alpha"))
    }

    @Test static func backReturnsToTheTechnologyFromItsProject() throws {
        let navigator = SjelNavigator()
        navigator.record(page: .mac(.projects))
        navigator.open(try #require(SjelRoute(url: URL(string: "sjel://mac/stack/TypeScript%207")!)))
        #expect(navigator.current.macPlace == MacPlace(tool: .appsInventory, tab: .stack))
        navigator.open(.technology("uv"))
        navigator.open(.project("own/alpha"))
        navigator.goBack()
        #expect(navigator.current == .technology("uv"))
        navigator.goBack()
        #expect(navigator.current == .technology("TypeScript 7"))
        navigator.goBack()
        #expect(navigator.current == .mac(.projects))
    }

    /// A click selects a listed row, so a filter closes it. A link and Back can open a hidden row, so the filter follows.
    @Test static func aRouteRowRevealsOnceThenCloses() {
        let alpha = SjelRoute.securityTarget("own/alpha"), beta = SjelRoute.securityTarget("own/beta")
        var seen: SjelRoute?
        func steps(_ rows: [(SjelRoute, RouteRow.Visibility)]) -> [RouteRow.Step] {
            rows.map { RouteRow(route: $0, visibility: $1).step(seen: &seen) }
        }
        #expect(steps([(alpha, .unknown), (alpha, .hidden), (alpha, .shown), (alpha, .hidden)]) == [.none, .reveal, .none, .close])
        #expect(steps([(.mac(.security), .unknown), (alpha, .hidden), (alpha, .shown)]) == [.none, .reveal, .none])
        #expect(steps([(beta, .hidden), (beta, .shown), (alpha, .hidden)]) == [.reveal, .none, .reveal])
    }

    @Test static func recordingAPageKeepsTheSelectedItem() {
        let navigator = SjelNavigator()
        navigator.record(page: .soundscape)
        #expect(navigator.current == .soundscape)
        #expect(!navigator.canGoBack, "the restored page starts the history")
        navigator.open(.package("zod"))
        navigator.record(page: .mac(.projects))
        #expect(navigator.current == .package("zod"), "the page of the item is already shown")
        navigator.record(page: .photos)
        navigator.goBack()
        #expect(navigator.current == .package("zod"))
    }

    @Test static func walkThroughOpensNeedsYou() {
        let navigator = SjelNavigator()
        navigator.walkThrough(from: "finding:x")
        #expect(navigator.current == .mac(.needsYou))
        #expect(navigator.walkThroughStart == "finding:x")
    }

    @Test static func stepIDsAreStableAndOrdered() {
        let finding = SecurityDigestItem(id: "f1", target: "Google Chrome", title: "Re-check", why: "Drift",
                                         actionCommand: "", score: 1, hardGate: false, autoFixable: false)
        let step = NeedsYouStep.finding(finding)
        #expect(step.id == "finding:f1")
        #expect(step.why == "Drift")
        #expect(step.guidance.hasPrefix("Check what changed"))
        let unnamed = SecurityDigestItem(id: nil, target: "repo", title: "Rotate", why: "", actionCommand: "",
                                         score: 1, hardGate: true, autoFixable: false)
        #expect(NeedsYouStep.finding(unnamed).id == "finding:repo|Rotate")
    }
}
