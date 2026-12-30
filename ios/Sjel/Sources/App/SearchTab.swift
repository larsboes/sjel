import RoomsKit
import RoomsUI
import SjelKit
import SwiftUI

/// The search tab: a way to every page, the gear by name, brand and place, and the projects by name. It runs on the iPhone, so no typed text leaves it.
struct SearchTab: View {
    @Environment(Vault.self) private var vault
    let services: AppServices
    let navigator: AppNavigator
    @State private var search = ""
    @State private var item: GearItem?

    var body: some View {
        let places = SearchPlace.find(search), items = found, projects = foundProjects, homelab = foundHomelab
        let flats = services.vaultContents.flats.filter { $0.localizedStandardContains(search) }
        NavigationStack {
            SjelGroupPage(hour: TodayClock.hour) {
                if !places.isEmpty {
                    SjelGroup("Go to") {
                        ForEach(places) { place in
                            Button { open(place.place) } label: { SjelGroupRow(place.title, systemImage: place.symbol) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("sjel.search.\(place.title)")
                        }
                    }
                }
                if !flats.isEmpty {
                    SjelGroup("Rooms") {
                        ForEach(flats, id: \.self) { flat in
                            Button {
                                search = ""
                                navigator.openFlat(flat, in: services.vaultContents.flats)
                            } label: {
                                SjelGroupRow(flat, systemImage: "house")
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("sjel.search.flat")
                        }
                    }
                }
                if !items.isEmpty {
                    SjelGroup("Gear") {
                        ForEach(items) { item in
                            Button { self.item = item } label: {
                                SjelGroupRow(item.name, detail: place(of: item), systemImage: "backpack")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !projects.isEmpty {
                    SjelGroup("Projects") {
                        ForEach(projects) { project in
                            Button { open(SjelPlace(tab: .library, page: .library(.project(project.name)))) } label: {
                                SjelGroupRow(project.title, detail: project.group, systemImage: "folder")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                ForEach(homelab) { group in
                    SjelGroup(homelabTitle(group.kind)) {
                        ForEach(group.entries, id: \.href) { entry in
                            if entry.kind == .trip || entry.kind == .place {
                                NavigationLink(value: entry.kind == .trip ? TravelResult.trip(entry.recordID) : .place(entry.recordID)) {
                                    SjelGroupRow(entry.title, detail: entry.detail, systemImage: homelabSymbol(entry.kind))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("sjel.search.\(entry.kind.rawValue)")
                            } else if let target = place(for: entry) {
                                Button { open(target) } label: {
                                    SjelGroupRow(entry.title, detail: entry.detail, systemImage: homelabSymbol(entry.kind))
                                }
                                .buttonStyle(.plain)
                            } else {
                                SjelGroupRow(entry.title, detail: entry.detail, systemImage: homelabSymbol(entry.kind))
                            }
                        }
                    }
                }
                if places.isEmpty, flats.isEmpty, items.isEmpty, projects.isEmpty, homelab.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .navigationTitle("Search")
            .searchable(text: $search, prompt: "Search")
            .navigationDestination(for: TravelResult.self) { result in
                switch result {
                case .place(let id): SavedPlacePage(id: id, store: Vault.records)
                case .trip(let id): TripPage(id: id, trips: services.trips, tracker: services.tripTracker)
                }
            }
        }
        .task(id: vault.root) { await vault.gear.load() }
        .task { await services.projects.refreshIfOld() }
        .task { await services.search.refreshIfOld() }
        .sheet(item: $item) { item in
            GearDetailsSheet(item, all: vault.gear.items) { [model = vault.gear] draft in try await model.change(item, draft.changes(to: item)) }
        }
    }

    /// From the copy on the iPhone (`GET /api/search`). Excludes projects and items already matched locally.
    private var foundHomelab: [HomelabSearch.Found] {
        guard search.contains(where: { !$0.isWhitespace }) else { return [] }
        let localProjects = Set(foundProjects.map(\.name))
        let localItems = Set(found.map(\.name))
        return (services.search.answer?.find(search) ?? []).compactMap { group in
            switch group.kind {
            case .trip, .place:
                return group
            case .project:
                let extra = group.entries.filter { !localProjects.contains($0.recordID) }
                return extra.isEmpty ? nil : HomelabSearch.Found(kind: .project, entries: extra)
            case .item:
                let extra = group.entries.filter { !localItems.contains($0.title) }
                return extra.isEmpty ? nil : HomelabSearch.Found(kind: .item, entries: extra)
            default:
                return nil
            }
        }
    }

    private enum TravelResult: Hashable {
        case trip(String), place(String)
    }

    private func homelabTitle(_ kind: HomelabSearch.Kind) -> String {
        switch kind {
        case .trip: "Trips"
        case .place: "Places"
        case .item: "Gear (Homelab)"
        case .project: "Projects (Homelab)"
        default: "Homelab"
        }
    }

    private func homelabSymbol(_ kind: HomelabSearch.Kind) -> String {
        switch kind {
        case .trip: "tram.fill"
        case .place: "mappin.and.ellipse"
        case .item: "backpack"
        case .project: "folder"
        default: "magnifyingglass"
        }
    }

    private func place(for entry: HomelabSearch.Entry) -> SjelPlace? {
        switch entry.kind {
        case .project: SjelPlace(tab: .library, page: .library(.project(entry.recordID)))
        case .item: SjelPlace(tab: .library, page: .library(.gear))
        default: nil
        }
    }

    /// The room and the shelf, or what the item is.
    private func place(of item: GearItem) -> String {
        let parts = [vault.gear.places.room(of: item), item.container].filter { !$0.isEmpty }
        return parts.isEmpty ? item.detail : parts.joined(separator: " · ")
    }

    private var found: [GearItem] {
        guard search.contains(where: { !$0.isWhitespace }) else { return [] }
        var filter = GearFilter()
        filter.search = search
        return Array(filter.apply(to: vault.gear.items, places: vault.gear.places).prefix(8))
    }

    /// From the copy on the iPhone.
    private var foundProjects: [HomelabProjects.Project] {
        guard search.contains(where: { !$0.isWhitespace }) else { return [] }
        return Array((services.projects.answer?.groups(search: search) ?? []).flatMap(\.projects).prefix(8))
    }

    private func open(_ place: SjelPlace) {
        search = ""
        navigator.open(place, keepsBikePage: services.bike.progress != nil)
    }
}

/// A page that the search can open, with other words for it.
struct SearchPlace: Identifiable {
    let title, symbol: String
    var words = ""
    let place: SjelPlace
    var id: String { title }

    static let all = [
        SearchPlace(title: "Calendar", symbol: "calendar", words: "events appointments today", place: SjelPlace(tab: .today, page: .todayList(.calendar))),
        SearchPlace(title: "Tasks", symbol: "checkmark.circle", words: "todo due projects ideas", place: SjelPlace(tab: .today, page: .todayList(.tasks))),
        SearchPlace(title: "Needs You", symbol: "bell.badge", words: "decisions nightly checks", place: SjelPlace(tab: .today, page: .todayList(.needs))),
        SearchPlace(title: "Events", symbol: "ticket", words: "concert festival go maybe link", place: SjelPlace(tab: .library, page: .library(.events))),
        SearchPlace(title: "Week Review", symbol: "calendar.badge.checkmark", words: "done late ideas free time", place: SjelPlace(tab: .library, page: .library(.week))),
        SearchPlace(title: "Capture", symbol: "plus.circle", words: "new task idea add", place: SjelPlace(sheet: .quick)),
        SearchPlace(title: "Inbox", symbol: "tray.fill", words: "notes triage", place: SjelPlace(tab: .library, page: .library(.inbox))),
        SearchPlace(title: "Sleep", symbol: "bed.double.fill", words: "night alarm wake", place: SjelPlace(tab: .soundscape, page: .sleepPlan)),
        SearchPlace(title: "Journal and Study", symbol: "book.closed.fill", words: "reflect mood cards vocabulary insights", place: SjelPlace(tab: .library, page: .library(.reflect))),
        SearchPlace(title: "Check-in", symbol: "sun.horizon", words: "mood reflect", place: SjelPlace(tab: .library, page: .library(.reflect), sheet: .checkIn(nil))),
        SearchPlace(title: "Travel", symbol: "tram.fill", words: "trip train ticket route", place: SjelPlace(tab: .travel, page: .trips)),
        SearchPlace(title: "Explore", symbol: "map", words: "travel map places journeys trips films events people stay", place: SjelPlace(tab: .travel, page: .explore)),
        SearchPlace(title: "Bike", symbol: "bicycle", words: "vanmoof", place: SjelPlace(tab: .travel, page: .bike)),
        SearchPlace(title: "Headphone Alarm", symbol: "headphones", words: "timer arrival", place: SjelPlace(tab: .soundscape, sheet: .headphoneAlarm)),
        SearchPlace(title: "Gear", symbol: "backpack.fill", words: "items", place: SjelPlace(tab: .library, page: .library(.gear))),
        SearchPlace(title: "Gear Gallery", symbol: "square.grid.2x2", words: "all gear photos packing wishlist", place: SjelPlace(tab: .library, page: .library(.gallery))),
        SearchPlace(title: "Outfits", symbol: "tshirt", words: "clothes wear today wardrobe", place: SjelPlace(tab: .library, page: .library(.outfits))),
        SearchPlace(title: "Goals", symbol: "scope", words: "life year focus next step plan", place: SjelPlace(tab: .library, page: .library(.goals))),
        SearchPlace(title: "Rooms", symbol: "square.split.bottomrightquarter.fill", words: "flat floor plan scan", place: SjelPlace(tab: .library, page: .library(.rooms))),
        SearchPlace(title: "Projects", symbol: "folder.fill", words: "repositories updates tasks", place: SjelPlace(tab: .library, page: .library(.projects))),
        SearchPlace(title: "Security", symbol: "shield.fill", words: "findings decisions vulnerabilities", place: SjelPlace(tab: .library, page: .library(.security))),
        SearchPlace(title: "Tools", symbol: "wrench.and.screwdriver.fill", words: "technologies stack radar", place: SjelPlace(tab: .library, page: .library(.tools))),
        SearchPlace(title: "Packages", symbol: "shippingbox.fill", words: "dependencies libraries npm pypi brew", place: SjelPlace(tab: .library, page: .library(.packages))),
        SearchPlace(title: "GitHub", symbol: "star.fill", words: "repositories stars", place: SjelPlace(tab: .library, page: .library(.repositories))),
        SearchPlace(title: "Map", symbol: "point.3.connected.trianglepath.dotted", words: "project connections graph", place: SjelPlace(tab: .library, page: .library(.map(nil)))),
        SearchPlace(title: "Homelab", symbol: "server.rack", words: "nodes machines server services", place: SjelPlace(tab: .library, page: .library(.homelab))),
        SearchPlace(title: "Settings", symbol: "gearshape", words: "vault health appearance reminders", place: SjelPlace(sheet: .settings)),
    ] + SjelWebArea.allCases.filter { $0 != .places }.map { area in // Travel has its own places.
        SearchPlace(title: area.title, symbol: area.symbol, words: area.words, place: SjelPlace(tab: .library, page: .library(.web(area))))
    }
    /// What shows before the first letter.
    private static let first = 5

    /// Every word of the search must start a word of the page. A match in the title comes first.
    static func find(_ search: String) -> [SearchPlace] {
        func words(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let wanted = words(search)
        guard !wanted.isEmpty else { return search.allSatisfy(\.isWhitespace) ? Array(all.prefix(first)) : [] }
        func matches(_ text: String) -> Bool { wanted.allSatisfy { word in words(text).contains { $0.hasPrefix(word) } } }
        let byTitle = all.filter { matches($0.title) }
        return byTitle + all.filter { place in !matches(place.title) && matches("\(place.title) \(place.words)") }
    }
}
