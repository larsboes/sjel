import Observation
import SjelKit

/// Where the Mac window is, as a route, with Back and Forward. The window applies the current
/// route to its sidebar tool and Apps & Security tab, and records the tool and tab you pick
/// by hand. A detail route (a package, a project, a technology, a target or a decision) opens its page with the inspector.
@MainActor @Observable final class SjelNavigator {
    private(set) var history = NavigationHistory()
    /// False until something opens a route. A fresh window then keeps its restored tool.
    private(set) var opened = false
    /// The decision the walk-through starts at. Needs You takes it and clears it.
    var walkThroughStart: String?

    var current: SjelRoute { history.current }
    var canGoBack: Bool { history.canGoBack }
    var canGoForward: Bool { history.canGoForward }

    func open(_ route: SjelRoute) {
        opened = true
        history.open(route)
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

extension SjelRoute {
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
