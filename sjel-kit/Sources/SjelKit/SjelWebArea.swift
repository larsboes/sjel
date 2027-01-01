import Foundation

/// A page of the web app that the apps show as a screen of their own, beside its native neighbours and without the menu of the web app.
/// A row goes when its native screen is better. `web/README.md#single-web-screens` says why each one is still a web page.
public enum SjelWebArea: String, CaseIterable, Hashable, Sendable {
    case life, board, journal, calendar, timeline, hours, tasks, trips, world, explore, people, places, rooms, wishlist, finance, investments, projects, reading, map, atlas, security, packages, mac

    /// The parts of its address below the web app.
    public var path: [String] {
        switch self {
        case .board: ["life", "board"]
        case .timeline: ["calendar", "timeline"]
        case .hours: ["calendar", "hours"]
        case .world: ["explore", "map"]
        case .wishlist: ["gear", "wishlist"]
        case .investments: ["finance", "investments"]
        case .packages: ["tools", "packages"]
        default: [rawValue]
        }
    }

    /// The area of a page, by the parts of its address. The longest path wins, so `/finance/investments` is not a page of Finance.
    static func of(_ page: [String]) -> SjelWebArea? {
        allCases.filter { page.starts(with: $0.path) }.max { $0.path.count < $1.path.count }
    }

    /// The page draws to every edge and has its own bar, so the bar of the app leaves while it shows.
    var fillsScreen: Bool { self == .world }

    public var title: String {
        switch self {
        case .life: "Life"
        case .board: "Board"
        case .journal: "Journal Notes"
        case .calendar: "Week"
        case .timeline: "Timeline"
        case .hours: "Hours"
        case .tasks: "All Tasks"
        case .trips: "Trip Planner"
        case .world: "Map"
        case .explore: "Graph"
        case .people: "People"
        case .places: "Places"
        case .rooms: "Rooms in 3D"
        case .wishlist: "Wishlist"
        case .finance: "Finance"
        case .investments: "Investments"
        case .projects: "Project Plans"
        case .reading: "Reading"
        case .map: "Technology Map"
        case .atlas: "Atlas"
        case .security: "Security Details"
        case .packages: "Package Details"
        case .mac: "Mac"
        }
    }

    public var symbol: String {
        switch self {
        case .life: "heart"
        case .board: "rectangle.3.group"
        case .journal: "book.closed"
        case .calendar: "calendar"
        case .timeline: "calendar.day.timeline.left"
        case .hours: "clock.badge.checkmark"
        case .tasks: "checklist"
        case .trips: "suitcase"
        case .world: "map"
        case .explore: "point.3.filled.connected.trianglepath.dotted"
        case .people: "person.2"
        case .places: "mappin.and.ellipse"
        case .rooms: "rotate.3d"
        case .wishlist: "star"
        case .finance: "eurosign.circle"
        case .investments: "chart.line.uptrend.xyaxis"
        case .projects: "list.bullet.rectangle"
        case .reading: "book"
        case .map: "circle.grid.cross"
        case .atlas: "square.3.layers.3d"
        case .security: "checkmark.shield"
        case .packages: "shippingbox"
        case .mac: "laptopcomputer"
        }
    }

    /// Other words that find it in the search of the iPhone and in ⌘K.
    public var words: String {
        switch self {
        case .life: "goals areas review year"
        case .board: "life goals moodboard pins pictures"
        case .journal: "diary months reflections write day"
        case .calendar: "calendar week events free time"
        case .timeline: "calendar trips tasks homelab quarter weeks ahead"
        case .hours: "calendar when I work free time slots availability days off"
        case .tasks: "todo steps projects due"
        case .trips: "plan days ideas packing costs"
        case .world: "places trips films events people hotels sleep layers world"
        case .explore: "connections path knowledge records technology"
        case .people: "contacts friends circles"
        case .places: "saved spots cities"
        case .rooms: "splat Gaussian walkthrough layout furniture 3D rooms"
        case .wishlist: "buy wishes decide prices"
        case .finance: "net worth accounts spending taxes"
        case .investments: "portfolio holdings plan shares"
        case .projects: "next step notes text sub-projects"
        case .reading: "read later links papers blogs feeds GitHub tools compare alternatives"
        case .map: "technologies groups needs you stack"
        case .security: "waits upstream updates answers"
        case .packages: "versions findings fixed places used in"
        case .atlas: "systems machines services data what runs where"
        case .mac: "storage ports services updates"
        }
    }
}
