import Foundation

/// A page of the web app that the apps show as a screen of their own, beside its native neighbours and without the menu of the web app.
/// A row goes when its native screen is better. `web/README.md#single-web-screens` says why each one is still a web page.
public enum SjelWebArea: String, CaseIterable, Hashable, Sendable {
    case life, calendar, tasks, trips, explore, people, places, rooms, wishlist, finance, investments, projects, map, atlas, security, packages, mac

    /// The parts of its address below the web app.
    public var path: [String] {
        switch self {
        case .wishlist: ["gear", "wishlist"]
        case .investments: ["finance", "investments"]
        case .packages: ["tools", "packages"]
        default: [rawValue]
        }
    }

    public var title: String {
        switch self {
        case .life: "Life"
        case .calendar: "Week"
        case .tasks: "All Tasks"
        case .trips: "Trip Planner"
        case .explore: "Graph"
        case .people: "People"
        case .places: "Places"
        case .rooms: "Rooms in 3D"
        case .wishlist: "Wishlist"
        case .finance: "Finance"
        case .investments: "Investments"
        case .projects: "Project Plans"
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
        case .calendar: "calendar"
        case .tasks: "checklist"
        case .trips: "suitcase"
        case .explore: "point.3.filled.connected.trianglepath.dotted"
        case .people: "person.2"
        case .places: "mappin.and.ellipse"
        case .rooms: "rotate.3d"
        case .wishlist: "star"
        case .finance: "eurosign.circle"
        case .investments: "chart.line.uptrend.xyaxis"
        case .projects: "list.bullet.rectangle"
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
        case .life: "goals moodboard board pictures year"
        case .calendar: "calendar week events free time"
        case .tasks: "todo steps projects due"
        case .trips: "plan days ideas packing costs"
        case .explore: "connections path films places people trips"
        case .people: "contacts friends circles"
        case .places: "saved spots cities"
        case .rooms: "splat Gaussian walkthrough layout furniture 3D rooms"
        case .wishlist: "buy wishes decide prices"
        case .finance: "net worth accounts spending taxes"
        case .investments: "portfolio holdings plan shares"
        case .projects: "next step notes text sub-projects"
        case .map: "technologies groups needs you stack"
        case .security: "waits upstream updates answers"
        case .packages: "versions findings fixed places used in"
        case .atlas: "systems machines services data what runs where"
        case .mac: "storage ports services updates"
        }
    }
}
