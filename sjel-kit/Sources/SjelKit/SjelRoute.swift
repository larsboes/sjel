import Foundation

/// One place in Sjel, as a `sjel://` link. Today, ⌘K, notifications and widgets open the same
/// place through it. The devices share the link format, not their data. Each app maps a route to
/// its own screen and decides what to do with a route it does not show.
public enum SjelRoute: Hashable, Sendable {
    case today
    case soundscape
    /// `sjel://soundscape/sleep`: tonight's sleep sound and wake time.
    case sleep
    case headphones
    case reflect
    case reflectCheckIn
    case vault
    case bike
    case transit
    case photos
    case calendar
    case documents
    case rooms
    case gear
    /// `sjel://homelab`: the homelab nodes' status.
    case homelab
    /// `sjel://tasks`: tasks and ideas. `sjel://task/<id>` opens one.
    case tasks
    case task(String)
    /// `sjel://capture`: the field for a new task, idea or note.
    case capture
    /// `sjel://week`: the review of the week.
    case week
    /// `sjel://events`: things to go to. `sjel://event/<id>` opens one.
    case events
    case event(String)
    /// `sjel://goals`: what counts this year. `sjel://goal/<id>` opens one.
    case goals
    case goal(String)
    /// `sjel://outfits`: saved sets of clothes.
    case outfits
    /// `sjel://map`: people, trips, films, events and places. `?record=event:<id>` chooses one.
    case map(record: String?)
    /// `sjel://mail`: the mail review of the Mac.
    case mail
    /// `sjel://web/<area>`: one page of the web app as a screen, such as `sjel://web/life`.
    case web(SjelWebArea)
    /// `sjel://web/<area>/<id>`: one record of that area, such as a place.
    case webRecord(SjelWebArea, String)
    /// `sjel://media?url=<link>`: a link for the Video tab, from a Share-menu Shortcut.
    case media(link: String?)
    case mac(MacSection)
    /// `sjel://mac/packages/<name>`: one package in the Projects section.
    case package(String)
    /// `sjel://mac/projects/<name>`: one project, by its name in the project overview, such as `own/alpha`.
    case project(String)
    /// `sjel://mac/stack/<name>`: one technology, by its name in the technology list, such as `TypeScript 7`.
    case technology(String)
    /// `sjel://mac/security/<name>`: one scanned target, by its name in the scan.
    case securityTarget(String)
    /// `sjel://decision/<id>`: one item of the decision queue, by its stable ID.
    case decision(String)

    public enum MacSection: String, CaseIterable, Sendable {
        case needsYou = "needs-you"
        case projects
        case stack
        case security
        case inventory
        case services
        case agents
        case finance

        public var title: String {
            switch self {
            case .needsYou: "Needs You"
            case .projects: "Projects"
            case .stack: "Stack"
            case .security: "Security"
            case .inventory: "Inventory"
            case .services: "Ports & Services"
            case .agents: "AI Agents"
            case .finance: "Finance"
            }
        }
    }

    public static let scheme = "sjel"

    /// Reads a `sjel://` link. Returns nil for another scheme or an unknown place.
    /// The hosts `security`, `services` and `agents` are older links and stay valid.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let host = url.host?.lowercased() else { return nil }
        let path = url.pathComponents.filter { $0 != "/" }
        switch host {
        case "today": self = .today
        case "soundscape": self = path.first == "sleep" ? .sleep : .soundscape
        case "headphones": self = .headphones
        case "reflect": self = path.first == "checkin" ? .reflectCheckIn : .reflect
        case "vault": self = .vault
        case "bike": self = .bike
        case "transit": self = .transit
        case "photos": self = .photos
        case "calendar": self = .calendar
        case "documents": self = .documents
        case "rooms": self = .rooms
        case "gear": self = .gear
        case "homelab": self = .homelab
        case "tasks": self = .tasks
        case "capture": self = .capture
        case "week": self = .week
        case "events": self = .events
        case "goals": self = .goals
        case "mail": self = .mail
        case "outfits": self = .outfits
        case "map":
            self = .map(record: URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "record" }?.value)
        case "task", "event", "goal":
            guard let id = path.first?.lowercased(), UUID(uuidString: id) != nil else { return nil }
            self = host == "task" ? .task(id) : host == "event" ? .event(id) : .goal(id)
        case "web":
            guard let area = path.first.flatMap(SjelWebArea.init) else { return nil }
            self = path.count > 1 ? .webRecord(area, path[1]) : .web(area)
        case "media":
            let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "url" }?.value
            self = .media(link: link)
        case "security": self = .mac(.security)
        case "services": self = .mac(.services)
        case "agents": self = .mac(.agents)
        case "mac":
            // A name such as `@types/node` or `own/alpha` spans several path parts.
            let name = path.dropFirst().joined(separator: "/")
            if !name.isEmpty, path[0] == "packages" {
                self = .package(name)
            } else if !name.isEmpty, path[0] == "projects" {
                self = .project(name)
            } else if !name.isEmpty, path[0] == "stack" {
                self = .technology(name)
            } else if !name.isEmpty, path[0] == "security" {
                self = .securityTarget(name)
            } else if let first = path.first {
                guard let section = MacSection(rawValue: first) else { return nil }
                self = .mac(section)
            } else {
                self = .mac(.needsYou)
            }
        case "decision":
            guard let id = path.first, !id.isEmpty else { return nil }
            self = .decision(id)
        default: return nil
        }
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .today: components.host = "today"
        case .soundscape: components.host = "soundscape"
        case .sleep: components.host = "soundscape"; components.path = "/sleep"
        case .headphones: components.host = "headphones"
        case .reflect: components.host = "reflect"
        case .reflectCheckIn: components.host = "reflect"; components.path = "/checkin"
        case .vault: components.host = "vault"
        case .bike: components.host = "bike"
        case .transit: components.host = "transit"
        case .photos: components.host = "photos"
        case .calendar: components.host = "calendar"
        case .documents: components.host = "documents"
        case .rooms: components.host = "rooms"
        case .gear: components.host = "gear"
        case .homelab: components.host = "homelab"
        case .tasks: components.host = "tasks"
        case .task(let id): components.host = "task"; components.path = "/" + id
        case .capture: components.host = "capture"
        case .week: components.host = "week"
        case .events: components.host = "events"
        case .event(let id): components.host = "event"; components.path = "/" + id
        case .goals: components.host = "goals"
        case .goal(let id): components.host = "goal"; components.path = "/" + id
        case .outfits: components.host = "outfits"
        case .map(let record):
            components.host = "map"
            if let record { components.queryItems = [URLQueryItem(name: "record", value: record)] }
        case .mail: components.host = "mail"
        case .web(let area): components.host = "web"; components.path = "/" + area.rawValue
        case .webRecord(let area, let id): components.host = "web"; components.path = "/" + area.rawValue + "/" + id
        case .media(let link):
            components.host = "media"
            if let link { components.queryItems = [URLQueryItem(name: "url", value: link)] }
        case .mac(let section): components.host = "mac"; components.path = "/" + section.rawValue
        case .package(let name): components.host = "mac"; components.path = "/packages/" + name
        case .project(let name): components.host = "mac"; components.path = "/projects/" + name
        case .technology(let name): components.host = "mac"; components.path = "/stack/" + name
        case .securityTarget(let name): components.host = "mac"; components.path = "/security/" + name
        case .decision(let id): components.host = "decision"; components.path = "/" + id
        }
        // Every case sets a host, so the components always form a URL.
        return components.url!
    }

    /// The route one level up, for the breadcrumb and Back on a cold start. Nil at the top.
    public var parent: SjelRoute? {
        switch self {
        case .today: nil
        case .sleep, .headphones: .soundscape
        case .reflectCheckIn: .reflect
        case .package, .project: .mac(.projects)
        case .technology: .mac(.stack)
        case .securityTarget: .mac(.security)
        case .decision: .mac(.needsYou)
        case .task, .capture, .week: .tasks
        case .event: .events
        case .goal: .goals
        case .outfits: .gear
        case .webRecord(let area, _): .web(area)
        case .mac(let section) where section != .needsYou: .mac(.needsYou)
        default: .today
        }
    }

    /// The screen that shows this route: a detail route maps to the page that holds it.
    /// History records a page change only, so selecting an item on the same page adds no step twice.
    public var page: SjelRoute {
        switch self {
        case .package, .project: .mac(.projects)
        case .technology: .mac(.stack)
        case .securityTarget: .mac(.security)
        case .decision: .mac(.needsYou)
        case .media: .media(link: nil)
        case .reflectCheckIn: .reflect
        case .task, .capture: .tasks
        case .event: .events
        case .goal: .goals
        case .map: .map(record: nil)
        case .webRecord(let area, _): .web(area)
        // The Mac shows the sleep plan inside Soundscape.
        case .sleep: .soundscape
        default: self
        }
    }

    /// A record of a web page by the link of its native screen, where that one can choose it. Every other route stays as it is.
    public var nativeRecord: SjelRoute {
        switch self {
        case .webRecord(.world, let id): .map(record: id)
        case .webRecord(.tasks, let id): .task(id)
        default: self
        }
    }

    /// True for one item on a page, such as a package, a project, a technology or a decision.
    public var isDetail: Bool {
        switch self {
        case .package, .project, .technology, .securityTarget, .decision, .task, .event, .goal: true
        default: false
        }
    }

    /// The path from Today to this route, this route last.
    public var trail: [SjelRoute] {
        var trail = [self]
        while let parent = trail.first?.parent { trail.insert(parent, at: 0) }
        return trail
    }

    public var title: String {
        switch self {
        case .today: "Today"
        case .soundscape: "Soundscape"
        case .sleep: "Sleep"
        case .headphones: "Headphones"
        case .reflect: "Reflect"
        case .reflectCheckIn: "Check-in"
        case .vault: "Vault"
        case .bike: "Bike"
        case .transit: "Transit"
        case .photos: "Photos"
        case .calendar: "Calendar"
        case .documents: "Documents"
        case .rooms: "Rooms"
        case .gear: "Gear"
        case .homelab: "Homelab"
        case .tasks: "Tasks"
        case .task: "Task"
        case .capture: "Capture"
        case .week: "Week Review"
        case .events: "Events"
        case .event: "Event"
        case .goals: "Goals"
        case .goal: "Goal"
        case .outfits: "Outfits"
        case .map: "Map"
        case .mail: "Mail"
        case .web(let area), .webRecord(let area, _): area.title
        case .media: "Media"
        case .mac(.needsYou): "Mac"
        case .mac(let section): section.title
        case .package(let name), .project(let name), .technology(let name), .securityTarget(let name): name
        case .decision: "Decision"
        }
    }
}
