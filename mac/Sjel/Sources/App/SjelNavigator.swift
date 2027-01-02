import Observation
import SjelKit

/// Where the Mac window is, as a route, with Back and Forward. The window applies the current
/// route to its sidebar tool and Apps & Security tab, and records the tool and tab you pick
/// by hand. A detail route (a package, a project, a technology, a target or a decision) opens its page with the inspector.
@MainActor @Observable final class SjelNavigator {
    private(set) var history = NavigationHistory()
    private let choice: ScreenChoice
    /// False until something opens a route. A fresh window then keeps its restored tool.
    private(set) var opened = false
    /// The decision the walk-through starts at. Needs You takes it and clears it.
    var walkThroughStart: String?

    var current: SjelRoute { history.current }
    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }

    init(choice: ScreenChoice = .shared) { self.choice = choice }

    /// - Parameter asWebPage: for what only the web page can do, such as planning a trip. Without it, Native Only opens the native screen.
    func open(_ route: SjelRoute, asWebPage: Bool = false) {
        opened = true
        history.open(choice.isNativeOnly && !asWebPage ? route.native : route)
    }

    /// Native Only was just turned on. Web pages give way to their native screens, and an open one without a native screen to Today.
    /// `page` is what the window shows, or showed before it closed.
    func leaveWebPages(from page: SjelRoute) {
        history.replace(\.native)
        if page.isWebPage { open(page.native.isWebPage ? .today : page.native) }
    }

    /// Records a page the window shows. Nothing changes if the current route is on that page,
    /// so a selected item stays selected while its page is visible.
    func record(page: SjelRoute) {
        guard current.page != page else { return }
        if opened { history.open(page) } else { history = NavigationHistory(start: page) }
    }

    /// Opens Needs You and steps through its decisions, starting at `id` or the first one.
    func walkThrough(from id: String?) {
        walkThroughStart = id ?? ""
        open(.mac(.needsYou))
    }

    func goBack() { history.goBack() }
    func goForward() { history.goForward() }
}

/// What the window shows for a route: the sidebar tool, and for Apps & Security its tab.
/// `tab` nil on Apps & Security means "the Inventory tab used last".
struct MacPlace: Equatable {
    var tool: SjelTool
    var tab: AppInventoryView.Tab?
}

extension SjelWebArea {
    /// The native screen for the same job, which Native Only opens instead. A new area does not compile without a decision.
    var standIn: SjelRoute? {
        switch self {
        case .world: .map(record: nil)
        case .tasks: .tasks
        case .life: .goals
        case .trips: .transit
        case .rooms: .rooms
        case .wishlist: .gear
        case .finance, .investments: .mac(.finance)
        case .map: .mac(.stack)
        case .security: .mac(.security)
        case .packages: .mac(.projects)
        case .mac: .mac(.services)
        // No native screen shows this: a canvas, the journal, a week (Calendar finds duplicates), the plans behind the repositories.
        case .board, .journal, .calendar, .timeline, .hours, .projects: nil
        case .explore, .people, .places, .reading, .atlas: nil
        }
    }
}

extension SjelRoute {
    /// The native screen for a page of the web app, where there is one. Every other route stays as it is.
    var native: SjelRoute {
        switch nativeRecord {
        case .web(let area), .webRecord(let area, _): area.standIn ?? self
        case let route: route
        }
    }

    var isWebPage: Bool { macPlace.tool.webArea != nil }

    /// The window place for this route. Routes that only the iPhone shows open Today.
    var macPlace: MacPlace {
        switch page {
        case .today, .reflect, .reflectCheckIn, .vault, .bike: MacPlace(tool: .today)
        case .transit: MacPlace(tool: .trip)
        case .soundscape, .sleep: MacPlace(tool: .soundscape)
        case .headphones: MacPlace(tool: .sonyHeadphones)
        case .tasks, .task, .capture: MacPlace(tool: .plan)
        case .week: MacPlace(tool: .weekReview)
        case .events, .event: MacPlace(tool: .events)
        case .goals, .goal: MacPlace(tool: .goals)
        case .outfits: MacPlace(tool: .outfits)
        case .map: MacPlace(tool: .worldMap)
        case .mail: MacPlace(tool: .mail)
        case .photos: MacPlace(tool: .photoReview)
        case .calendar: MacPlace(tool: .calendarReview)
        case .documents: MacPlace(tool: .documents)
        case .rooms: MacPlace(tool: .rooms)
        case .gear: MacPlace(tool: .gear)
        case .media: MacPlace(tool: .media)
        case .mac(.needsYou), .decision: MacPlace(tool: .appsInventory, tab: .actionQueue)
        case .mac(.projects), .package, .project: MacPlace(tool: .appsInventory, tab: .projects)
        case .mac(.stack), .technology: MacPlace(tool: .appsInventory, tab: .stack)
        case .mac(.security), .securityTarget: MacPlace(tool: .appsInventory, tab: .security)
        case .mac(.inventory): MacPlace(tool: .appsInventory, tab: nil)
        case .mac(.services): MacPlace(tool: .services)
        case .homelab: MacPlace(tool: .homelab)
        case .web(.world): MacPlace(tool: .worldMap)
        // Native has the goals and the look back. The board is a tab beside them.
        case .web(.life): MacPlace(tool: .goals)
        case .web(.finance): MacPlace(tool: .finance)
        case .web(.mac): MacPlace(tool: .services)
        case .web(.security): MacPlace(tool: .appsInventory, tab: .security)
        case .web(.packages): MacPlace(tool: .appsInventory, tab: .projects)
        case .web(let area), .webRecord(let area, _): MacPlace(tool: SjelTool.allCases.first { $0.webArea == area } ?? .today)
        case .mac(.agents): MacPlace(tool: .agents)
        case .mac(.finance): MacPlace(tool: .finance)
        }
    }

    /// The page route for a window place, the inverse of `macPlace`.
    static func page(tool: SjelTool, tab: AppInventoryView.Tab) -> SjelRoute {
        guard tool == .appsInventory else { return tool.info.route }
        return switch tab.section {
        case .needsYou: .mac(.needsYou)
        case .projects: .mac(.projects)
        case .stack: .mac(.stack)
        case .security: .mac(.security)
        case .inventory: .mac(.inventory)
        }
    }
}
