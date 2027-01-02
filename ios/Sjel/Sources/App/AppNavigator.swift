import RoomsKit
import SjelKit
import SoundscapeKit
import SoundscapeUI
import SwiftUI

enum SjelTab: Hashable {
    case today, map, soundscape, library, search
}

/// A page of the Library tab.
enum LibraryPage: Hashable {
    case more, travel, savedMap, bike, places, inbox, tasks, events, week, goals, reflect, gear, gallery, outfits, rooms, homelab, projects, security, tools, packages, repositories
    case flat(String)
    /// One saved place and one trip, by their ID.
    case place(String), trip(String)
    /// One page of the web app.
    case web(SjelWebArea)
    /// By its name, such as `own/alpha`.
    case project(String)
    /// The list of tools with this one open.
    case tool(String)
    /// The project map around this node, such as `technology:Swift`.
    case map(String?)

    /// For the count of opened pages and the tests. It never names a project or a tool.
    var id: String {
        switch self {
        case .flat: "flat"
        case .place: "place"
        case .trip: "trip"
        case .project: "project"
        case .tool: "tool"
        case .map: "map"
        case .web(let area): "web-\(area.rawValue)"
        case .more, .travel, .savedMap, .bike, .places, .inbox, .tasks, .events, .week, .goals, .reflect, .gear, .gallery, .outfits, .rooms, .homelab, .projects, .security, .tools, .packages, .repositories: "\(self)"
        }
    }

    /// The pages on the way to it, so that Back leads through the list.
    var path: [LibraryPage] {
        switch self {
        case .project: [.projects, self]
        case .flat: [.rooms, self]
        case .place: [.places, self]
        case .bike, .trip: [.travel, self]
        default: [self]
        }
    }
}

/// Where a link leads on the iPhone.
struct SjelPlace: Equatable {
    /// Nil keeps the current tab.
    var tab: SjelTab?
    var page: Page?
    /// Nil closes the open sheet, which would cover the page. Unsaved input stays in its draft.
    var sheet: AppSheet?

    /// A page inside a tab. Without one, the tab stays where it was.
    enum Page: Equatable {
        case todayList(TodayListView.Page)
        case sleepPlan
        /// Nil shows the list of the Library.
        case library(LibraryPage?)
    }
}

extension SjelRoute {
    /// The place of this route, or nil for a place that only the Mac has.
    var place: SjelPlace? {
        switch self {
        case .today: SjelPlace(tab: .today)
        case .calendar: SjelPlace(tab: .today, page: .todayList(.calendar))
        case .mac(.needsYou), .decision: SjelPlace(tab: .today, page: .todayList(.needs))
        case .soundscape: SjelPlace(tab: .soundscape)
        case .sleep: SjelPlace(tab: .soundscape, page: .sleepPlan)
        case .headphones: SjelPlace(tab: .soundscape, sheet: .headphoneAlarm)
        case .reflect: SjelPlace(tab: .library, page: .library(.reflect))
        case .reflectCheckIn: SjelPlace(tab: .library, page: .library(.reflect), sheet: .checkIn(nil))
        case .vault: SjelPlace(tab: .library, page: .library(nil))
        case .rooms: SjelPlace(tab: .library, page: .library(.rooms))
        case .gear: SjelPlace(tab: .library, page: .library(.gear))
        case .bike: SjelPlace(tab: .library, page: .library(.bike))
        case .transit: SjelPlace(tab: .library, page: .library(.travel))
        case .homelab: SjelPlace(sheet: .homelab)
        case .tasks, .task: SjelPlace(tab: .today, page: .todayList(.tasks))
        case .capture: SjelPlace(sheet: .quick)
        case .week: SjelPlace(tab: .library, page: .library(.week))
        // The review is on the Mac.
        case .mail: SjelPlace(tab: .today)
        case .events, .event: SjelPlace(tab: .library, page: .library(.events))
        case .goals, .goal: SjelPlace(tab: .library, page: .library(.goals))
        case .outfits: SjelPlace(tab: .library, page: .library(.outfits))
        case .map: SjelPlace(tab: .map)
        case .web(.world), .webRecord(.world, _): SjelPlace(tab: .map)
        // The Mac opens the record itself.
        case .web(let area), .webRecord(let area, _): SjelPlace(tab: .library, page: .library(.web(area)))
        case .mac(.projects): SjelPlace(tab: .library, page: .library(.projects))
        case .project(let name): SjelPlace(tab: .library, page: .library(.project(name)))
        case .mac(.security), .securityTarget: SjelPlace(tab: .library, page: .library(.security))
        case .mac(.stack): SjelPlace(tab: .library, page: .library(.tools))
        case .technology(let name): SjelPlace(tab: .library, page: .library(.tool(name)))
        case .photos, .documents, .media, .mac, .package: nil
        }
    }
}

extension SjelRoute {
    /// The place in Native Only: the native page of a web page that has one, with the record where that page can choose it.
    var nativePlace: SjelPlace? {
        switch nativeRecord {
        case .web(.world): place
        case .webRecord(.places, let id): SjelPlace(tab: .library, page: .library(.place(id)))
        case .webRecord(.trips, let id): SjelPlace(tab: .library, page: .library(.trip(id)))
        case .web(let area), .webRecord(let area, _): area.standIn.map { SjelPlace(tab: .library, page: .library($0)) } ?? place
        case let route: route.place
        }
    }
}

/// A page above the Sound tab.
enum SoundPage: Hashable { case player }

extension SjelHandoff.Destination {
    /// The route that opens what the other device showed. Nil for a place that only the Mac has.
    var route: SjelRoute? {
        switch self {
        case .today: .today
        case .soundscape: .soundscape
        case .rooms: .rooms
        case .vault: .vault
        case .calendar, .transit: .transit
        case .bike: .bike
        case .reflect: .reflect
        case .photos: nil
        }
    }
}

/// Where the app is: the tab, the open page of each tab, and the sheet.
@MainActor @Observable
final class AppNavigator {
    private let choice: ScreenChoice
    var tab: SjelTab = .today
    var sheet: AppSheet? {
        didSet { if sheet != nil { covered = true } }
    }
    /// The folder picker for the vault.
    var pickingVault = false

    /// The open list of Today. A widget can open it.
    var todayPage: TodayListView.Page?
    /// A path, not an on/off flag: a flag set while a sheet closes can push a page that SwiftUI never draws.
    var soundPath: [SoundPage] = []
    var soundscapePage: SoundscapePage?
    var libraryPath: [LibraryPage] = []
    /// The identity of the navigation stack of each tab. A page that SwiftUI pushes while a sheet closes can stay empty or lose its title.
    /// So a link that comes then gives its tab a new stack, which starts with the page.
    private(set) var stacks: [SjelTab: Int] = [:]
    /// Until SwiftUI reports that the sheet is gone. It never reports a sheet that it had not shown yet. Then one more stack is new.
    @ObservationIgnored private var covered = false

    init(choice: ScreenChoice = .shared) { self.choice = choice }

    /// Native Only was just turned on. An open web page gives way to its native page, or to the page below it.
    func leaveWebPages() {
        libraryPath = libraryPath.reduce(into: []) { path, page in
            guard case .web(let area) = page else { return path.append(page) }
            if let native = area.standIn, native != path.last { path.append(native) }
        }
        // A button can push a web page that no path knows. A new stack drops it.
        for tab in [SjelTab.today, .library] { stacks[tab, default: 0] += 1 }
    }

    /// Opens a `sjel://` route. Routes that only the Mac shows change nothing.
    /// `keepsBikePage`: the bike page stays open while a bell uploads.
    func open(_ route: SjelRoute, keepsBikePage: Bool = false) {
        if let place = choice.isNativeOnly ? route.nativePlace : route.place { open(place, keepsBikePage: keepsBikePage) }
    }

    func open(_ place: SjelPlace, keepsBikePage: Bool = false) {
        let pages = (todayPage, soundPath, libraryPath)
        show(place, keepsBikePage: keepsBikePage)
        if covered, !keepsBikePage, let tab = place.tab, pages != (todayPage, soundPath, libraryPath) { stacks[tab, default: 0] += 1 }
    }

    func sheetClosed() { covered = sheet != nil }

    private func show(_ place: SjelPlace, keepsBikePage: Bool) {
        sheet = place.sheet
        if let tab = place.tab { self.tab = tab }
        switch place.page {
        case .todayList(let page): todayPage = page
        case .sleepPlan: showPlayer(.sleep)
        case .library(let page): openLibrary(page?.path ?? [], keepsBikePage: keepsBikePage)
        case nil: break
        }
    }

    private func openLibrary(_ path: [LibraryPage], keepsBikePage: Bool) {
        guard keepsBikePage, let bike = libraryPath.firstIndex(of: .bike) else { return libraryPath = path }
        let kept = Array(libraryPath[...bike])
        libraryPath = kept.starts(with: path) ? kept : kept + path
    }

    /// Spotlight can still name a flat that was renamed or belonged to another vault.
    func openFlat(_ name: String, in flats: [String]) {
        let page: LibraryPage = flats.first(where: { $0 == name }).map(LibraryPage.flat) ?? .rooms
        open(SjelPlace(tab: .library, page: .library(page)))
    }

    /// Opens the player page. Nil shows Listen.
    func showPlayer(_ page: SoundscapePage?) {
        tab = .soundscape
        soundscapePage = page
        soundPath = [.player]
    }

    /// What Handoff offers to the Mac.
    var handoffDestination: SjelHandoff.Destination {
        switch tab {
        case .today: .today
        case .soundscape: .soundscape
        case .map: .transit
        case .library:
            switch libraryPath.last {
            case .rooms, .flat: .rooms
            case .reflect: .reflect
            case .travel, .trip: .transit
            case .bike: .bike
            default: .vault
            }
        case .search: .today
        }
    }
}
