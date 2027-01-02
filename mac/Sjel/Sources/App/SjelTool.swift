import RoomsKit
import SjelKit
import SwiftUI

let sjelDisplayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
    ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
    ?? "Sjel"

extension Notification.Name {
    static let sjelTogglePalette = Notification.Name("sjel.togglePalette")
}

/// The tools of the main window, in the order of the sidebar and the menu. The raw values are saved, so do not rename them.
enum SjelTool: String, Hashable, CaseIterable {
    case today
    case worldMap, graph
    case trip, planner, plan, weekReview, tasks, calendarReview, week, hours, timeline, goals, board = "life", journal, events, mail
    case soundscape, sonyHeadphones, gear, outfits, wishlist, rooms, roomsWeb, people, places, finance, investments, photoReview, media, documents
    case projects, reading, appsInventory, homelab, services, atlas, techMap, agents
    /// Opens the Settings window.
    case systemPermissions

    /// A section of the sidebar and of the menu-bar popover.
    enum Group: String, CaseIterable {
        case plan = "Plan", home = "Home", workshop = "Workshop"

        var tools: [SjelTool] { SjelTool.allCases.filter { $0.info.group == self } }
    }

    /// The table of tools. The Workspace menu, the sidebar, ⌘K, the menu-bar popover and Handoff read it.
    /// A new tool needs a case, its row here, its page in `SjelWindowDetail.swift` and its link in `SjelRoute.macPlace`.
    var info: SjelToolInfo {
        switch self {
        case .today:
            SjelToolInfo(name: "today", title: "Today", symbol: "sparkles.rectangle.stack", group: nil, shortcut: SjelShortcut("0"), route: .today,
                         palette: .init(title: "Today Dashboard", subtitle: "Workspace overview"))
        case .plan:
            SjelToolInfo(name: "tasks", title: "Tasks", symbol: "checkmark.circle", group: .plan, shortcut: SjelShortcut("9"), route: .tasks,
                         palette: .init(subtitle: "Now, next, later and ideas"))
        case .weekReview:
            SjelToolInfo(name: "week-review", title: "Week Review", symbol: "calendar.badge.checkmark", group: .plan, route: .week,
                         palette: .init(subtitle: "Done, late, ideas, open events and free time"))
        case .events:
            SjelToolInfo(name: "events", title: "Events", symbol: "ticket", group: .plan, route: .events,
                         palette: .init(subtitle: "Read an event link and say go, maybe or not"))
        case .goals:
            SjelToolInfo(name: "goals", title: "Goals", symbol: "scope", group: .plan, shortcut: SjelShortcut("8"), route: .goals,
                         palette: .init(subtitle: "Up to three in focus, their next step and the look back"))
        case .worldMap:
            SjelToolInfo(name: "map", title: "Map", symbol: "map", group: nil, route: .map(record: nil),
                         palette: .init(subtitle: "Places, trips, films, events and people to stay with"))
        case .outfits:
            SjelToolInfo(name: "outfits", title: "Outfits", symbol: "hanger", group: .home, route: .outfits,
                         palette: .init(subtitle: "An idea for today and saved sets from your gear"))
        case .mail:
            SjelToolInfo(name: "mail", title: "Mail", symbol: "envelope", group: .plan, route: .mail,
                         palette: .init(title: "Mail Review", subtitle: "Gmail inbox: save a mail as task, event, gear or note, then archive it"))
        case .photoReview:
            SjelToolInfo(name: "photos", title: "Photos", symbol: "photo.on.rectangle.angled", group: .home, shortcut: SjelShortcut("1"), route: .photos,
                         handoff: .photos, palette: .init(id: "nav.photo", subtitle: "Review Photos or build a trip journal"))
        case .calendarReview:
            SjelToolInfo(name: "calendar", title: "Calendar", symbol: "calendar", group: .plan, shortcut: SjelShortcut("2"), route: .calendar,
                         handoff: .calendar, palette: .init(subtitle: "Duplicates & Obsidian event preview"))
        case .documents:
            SjelToolInfo(name: "documents", title: "Documents", symbol: "doc.text.viewfinder", group: .home, shortcut: SjelShortcut("3"), route: .documents,
                         palette: .init(subtitle: "Read scans and review PDF splits locally"))
        case .finance:
            SjelToolInfo(name: "finance", title: "Finance", symbol: "eurosign.circle", group: .home, route: .mac(.finance),
                         palette: .init(subtitle: "Net worth, accounts, portfolio, sale plan and spending"))
        case .soundscape:
            SjelToolInfo(name: "soundscape", title: "Soundscape", symbol: "waveform", group: .home, shortcut: SjelShortcut("4"), route: .soundscape,
                         handoff: .soundscape, palette: .init(subtitle: "Open generative player in main window"))
        case .sonyHeadphones:
            SjelToolInfo(name: "sony", title: "Headphones", symbol: "headphones", group: .home, route: .headphones,
                         palette: .init(subtitle: "Sony ANC & Ambient Sound controls (Global ⌃⌥A)"))
        case .trip:
            SjelToolInfo(name: "trip", title: "Travel", symbol: "suitcase", group: .plan, route: .transit, handoff: .transit,
                         palette: .init(subtitle: "Days, stops and map of the current or last trip"))
        case .rooms:
            SjelToolInfo(name: "rooms", title: "Rooms", symbol: "cube", group: .home, shortcut: SjelShortcut("5"), route: .rooms, handoff: .rooms,
                         palette: .init(subtitle: "Browse RoomPlan scans & check furniture fit"))
        case .gear:
            SjelToolInfo(name: "gear", title: "Gear", symbol: "tshirt", group: .home, route: .gear, handoff: .rooms,
                         palette: .init(subtitle: "Browse items and set their room and shelf"))
        case .media:
            SjelToolInfo(name: "media", title: "Media", symbol: "film.stack", group: .home, shortcut: SjelShortcut("6"), route: .media(link: nil),
                         palette: .init(subtitle: "Download or tag audio & video"))
        case .appsInventory:
            // `SjelRoute.page(tool:tab:)` picks the route of the open tab.
            SjelToolInfo(name: "apps", title: "Apps & Security", symbol: "desktopcomputer", group: .workshop, shortcut: SjelShortcut("7"), route: .mac(.needsYou),
                         help: "Needs You, Projects, Security and Inventory",
                         palette: .init(subtitle: "Action Queue, Homebrew, Projects & Security", symbol: "checkmark.shield"))
        case .services:
            SjelToolInfo(name: "services", title: "Ports & Services", symbol: "network", group: .workshop, route: .mac(.services),
                         palette: .init(subtitle: "Live listening ports, Sjel agents, and safe stop controls"))
        case .homelab:
            SjelToolInfo(name: "homelab", title: "Homelab", symbol: "server.rack", group: .workshop, route: .homelab,
                         help: "The machines of the homelab and Minecraft, loaded when you open it",
                         palette: .init(subtitle: "Machines and Minecraft"))
        case .agents:
            SjelToolInfo(name: "agents", title: "AI Agents", symbol: "terminal", group: .workshop, route: .mac(.agents),
                         palette: .init(subtitle: "Prompt drift and skills per coding agent"))
        case .week: page(.calendar, .plan)
        case .timeline: page(.timeline, .plan)
        case .hours: page(.hours, .plan)
        case .tasks: page(.tasks, .plan)
        case .investments: page(.investments, .home)
        // The saved choice of screens has the older name.
        case .board: page(.board, .plan, name: "web-life")
        case .journal: page(.journal, .plan)
        case .people: page(.people, .home)
        case .planner: page(.trips, .plan)
        case .graph: page(.explore, nil)
        case .places: page(.places, .home)
        case .roomsWeb: page(.rooms, .home)
        case .wishlist: page(.wishlist, .home)
        case .projects: page(.projects, .workshop)
        case .reading: page(.reading, .workshop)
        case .atlas: page(.atlas, .workshop)
        case .techMap: page(.map, .workshop)
        case .systemPermissions:
            // The Sjel menu already has Settings.
            SjelToolInfo(name: "permissions", title: "Settings", symbol: "gearshape", group: nil, shortcut: SjelShortcut(","), route: .today,
                         palette: .init(subtitle: "Appearance, Today, calendars, keys, permissions and the installed app"), leftOut: [.menu])
        }
    }

    /// A tool that is one page of the web app. The popover holds only native tools.
    private func page(_ area: SjelWebArea, _ group: Group?, name: String? = nil) -> SjelToolInfo {
        SjelToolInfo(name: name ?? "web-\(area.rawValue)", title: area.title, symbol: area.symbol, group: group, route: .web(area),
                     palette: .init(subtitle: area.words), leftOut: [.popover])
    }

    /// WebKit zooms a web page, and the Map is one too. A page with an inspector zooms its parts itself. The stage of Rooms has its own zoom.
    var zoomsItself: Bool { webArea != nil || [.worldMap, .rooms, .appsInventory].contains(self) }

    /// The page of the web app that this tool shows.
    var webArea: SjelWebArea? { if case .web(let area) = info.route { area } else { nil } }

    /// The tools that wait until the owner turns them on in Settings, Screens. ⌘K, the Workspace menu and a link open them anyway.
    private static let quiet: Set<SjelTool> = [.tasks, .week, .timeline, .board, .journal, .sonyHeadphones, .places, .documents, .projects, .homelab,
                                               .services, .atlas, .techMap, .agents, .reading]

    var isShownByDefault: Bool { !Self.quiet.contains(self) }

    /// The sidebar, the tabs of a row and the popover list it.
    @MainActor func isShown(_ choice: ScreenChoice = .shared) -> Bool {
        !isLeftOut(choice) && choice.isShown(info.name, byDefault: isShownByDefault, standsIn: standsIn(choice))
    }

    @MainActor func show(_ isShown: Bool, _ choice: ScreenChoice = .shared) {
        choice.show(isShown, info.name, byDefault: isShownByDefault, standsIn: standsIn(choice))
    }

    /// No list has a page of the web app in Native Only. ⌘K and a link still open it.
    @MainActor func isLeftOut(_ choice: ScreenChoice = .shared) -> Bool { choice.isNativeOnly && webArea != nil }

    /// A web page with this native screen was in the lists. A tab was there only with its row.
    @MainActor private func standsIn(_ choice: ScreenChoice) -> Bool {
        func wasShown(_ tool: SjelTool) -> Bool { choice.isShownInBoth(tool.info.name, byDefault: tool.isShownByDefault) }
        return Self.allCases.contains { $0.webArea?.standIn?.macPlace.tool == self && wasShown($0) && wasShown($0.sidebarRow) }
    }

    /// The tool for what the iPhone showed. A place without its own tool opens Today.
    static func tool(for destination: SjelHandoff.Destination?) -> SjelTool {
        switch destination {
        case .vault, .rooms: .rooms // The Mac shows no vault. Its rooms are the closest place.
        case .transit: .trip
        default: allCases.first { $0.info.handoff == destination } ?? .today
        }
    }

    /// Sidebar rows that hold several tools, as tabs in the window toolbar. The row's own tool
    /// comes first. Apps & Security contributes one tab per section, so the window shows one tab bar.
    static let rowTabs: [SjelTool: [SjelRowTab]] = [
        .plan: [SjelRowTab(title: "Tasks", tool: .plan), SjelRowTab(title: "Week Review", tool: .weekReview), SjelRowTab(title: "All Tasks", tool: .tasks)],
        .calendarReview: [SjelRowTab(title: "Review", tool: .calendarReview), SjelRowTab(title: "Week", tool: .week), SjelRowTab(title: "Hours", tool: .hours), SjelRowTab(title: "Timeline", tool: .timeline)],
        // Finance has an Investments tab of its own below this switch.
        .finance: [SjelRowTab(title: "Finance", tool: .finance), SjelRowTab(title: "Portfolio", tool: .investments)],
        .trip: [SjelRowTab(title: "Travel", tool: .trip), SjelRowTab(title: "Planner", tool: .planner), SjelRowTab(title: "Places", tool: .places)],
        .rooms: [SjelRowTab(title: "Scans", tool: .rooms), SjelRowTab(title: "3D", tool: .roomsWeb)],
        .goals: [SjelRowTab(title: "Goals", tool: .goals), SjelRowTab(title: "Board", tool: .board)],
        .gear: [SjelRowTab(title: "Gear", tool: .gear), SjelRowTab(title: "Outfits", tool: .outfits), SjelRowTab(title: "Wishlist", tool: .wishlist)],
        .atlas: [SjelRowTab(title: "Atlas", tool: .atlas), SjelRowTab(title: "Technology Map", tool: .techMap)],
        .soundscape: [SjelRowTab(title: "Soundscape", tool: .soundscape), SjelRowTab(title: "Headphones", tool: .sonyHeadphones)],
        .appsInventory: AppInventoryView.TopSection.allCases.map { SjelRowTab(title: $0.rawValue, tool: .appsInventory, section: $0) },
    ]

    /// The tabs of this row that show, with the open one. One alone needs no tab bar.
    @MainActor func shownTabs(open: SjelTool?, _ choice: ScreenChoice = .shared) -> [SjelRowTab] {
        let tabs = (Self.rowTabs[self] ?? []).filter { $0.tool == self || $0.tool == open || $0.tool.isShown(choice) }
        return tabs.count > 1 ? tabs : []
    }

    /// The sidebar row that shows this tool.
    var sidebarRow: SjelTool { Self.rowTabs.first { $0.value.contains { $0.tool == self } }?.key ?? self }
}

struct SjelRowTab: Hashable {
    let title: String
    let tool: SjelTool
    var section: AppInventoryView.TopSection?
}

/// One row of the table of tools.
struct SjelToolInfo {
    /// The end of the accessibility identifier in the sidebar.
    let name: String
    let title: String
    let symbol: String
    /// Nil for Today, Map and Graph, which stand above the groups, and for Settings.
    let group: SjelTool.Group?
    var shortcut: SjelShortcut?
    let route: SjelRoute
    /// What the iPhone opens for this tool.
    var handoff: SjelHandoff.Destination = .today
    /// The tooltip in the sidebar.
    var help: String?
    let palette: Palette
    /// The lists that do not show this tool.
    var leftOut: Set<List> = []

    enum List { case menu, popover }

    /// The entry in ⌘K, where it differs from the sidebar. Its search reads the title and the subtitle.
    struct Palette {
        /// Saved with the recent entries, so do not rename it. Nil uses `nav.` and the name.
        var id: String?
        var title: String?
        let subtitle: String
        var symbol: String?
    }
}

/// The shortcuts that work in the whole app. A page can have its own.
struct SjelShortcut {
    let character: Character
    var modifiers: EventModifiers = .command

    init(_ character: Character, _ modifiers: EventModifiers = .command) {
        self.character = character
        self.modifiers = modifiers
    }

    static let palette = SjelShortcut("k")
    static let back = SjelShortcut("[")
    static let forward = SjelShortcut("]")
    static let zoomIn = SjelShortcut("+")
    static let zoomOut = SjelShortcut("-")
    /// ⌘0 opens Today.
    static let actualSize = SjelShortcut("0", [.command, .option])
    static let playPause = SjelShortcut("p", [.control, .option])
    static let cycleANC = SjelShortcut("a", [.control, .option])
    static let popOut = SjelShortcut("s", [.command, .option])
    static let flow = SjelShortcut("f", [.command, .option])
    /// Works in every app.
    static let capture = SjelShortcut("n", [.control, .option])
    /// One for each of the first nine sounds.
    static let modes = (1...9).map { SjelShortcut(Character("\($0)"), .control) }

    static let all = [palette, back, forward, zoomIn, zoomOut, actualSize, playPause, cycleANC, popOut, flow, capture] + modes + SjelTool.allCases.compactMap(\.info.shortcut)

    var combination: KeyboardShortcut { KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers) }

    /// For example `⌘⌥S`.
    var label: String {
        (modifiers.contains(.control) ? "⌃" : "") + (modifiers.contains(.command) ? "⌘" : "")
            + (modifiers.contains(.option) ? "⌥" : "") + character.uppercased()
    }
}
