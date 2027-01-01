import SjelKit
import SwiftUI

/// One screen that the Library can list. A new page needs a row here. The search and More Screens read the same table.
struct LibraryScreen: Identifiable {
    enum Group: String, CaseIterable { case plan = "Plan", home = "Home", workshop = "Workshop" }

    let page: LibraryPage
    let title, symbol: String
    /// Other words that find it in the search.
    let words: String
    let group: Group
    /// The Library lists it before the owner chooses. The others wait under More Screens.
    let isShownByDefault: Bool
    var id: String { page.id }

    @MainActor var isShown: Bool { ScreenChoice.shared.isShown(id, byDefault: isShownByDefault) }

    static let all: [LibraryScreen] = [
        screen(.travel, "Travel", "tram.fill", "trip train ticket route", .plan, shown: true),
        screen(.tasks, "Tasks", "checkmark.circle.fill", "todo due projects ideas reminders", .plan, shown: true),
        screen(.goals, "Goals", "scope", "life year focus next step plan", .plan, shown: true),
        screen(.events, "Events", "ticket.fill", "concert festival go maybe link", .plan, shown: true),
        screen(.savedMap, "Offline Map", "map.fill", "places trips films without connection native", .plan),
        screen(.week, "Week Review", "calendar.badge.checkmark", "done late ideas free time", .plan),
        screen(.inbox, "Inbox", "tray.fill", "notes triage", .plan),
        screen(.reflect, "Journal and Study", "book.closed.fill", "reflect mood cards vocabulary insights", .plan),
        web(.life, .plan), web(.board, .plan), web(.journal, .plan), web(.calendar, .plan), web(.tasks, .plan), web(.trips, .plan),

        screen(.gear, "Gear", "backpack.fill", "items", .home, shown: true),
        screen(.rooms, "Rooms", "square.split.bottomrightquarter.fill", "flat floor plan scan", .home, shown: true),
        web(.people, .home, shown: true), web(.finance, .home, shown: true),
        screen(.outfits, "Outfits", "tshirt.fill", "clothes wear today wardrobe", .home),
        screen(.gallery, "Gear Gallery", "square.grid.2x2.fill", "all gear photos packing wishlist", .home),
        screen(.places, "Places", "mappin.and.ellipse", "saved spots cities", .home),
        screen(.bike, "Bike", "bicycle", "vanmoof", .home),
        web(.rooms, .home), web(.wishlist, .home), web(.investments, .home),

        web(.explore, .workshop, shown: true),
        web(.reading, .workshop),
        screen(.projects, "Projects", "folder.fill", "repositories updates tasks", .workshop, shown: true),
        screen(.security, "Security", "shield.fill", "findings decisions vulnerabilities", .workshop, shown: true),
        screen(.homelab, "Homelab", "server.rack", "nodes machines server services", .workshop),
        screen(.tools, "Tools", "wrench.and.screwdriver.fill", "technologies stack radar", .workshop),
        screen(.packages, "Packages", "shippingbox.fill", "dependencies libraries npm pypi brew", .workshop),
        screen(.repositories, "GitHub", "star.fill", "repositories stars", .workshop),
        screen(.map(nil), "Project Links", "point.3.connected.trianglepath.dotted", "project connections technology", .workshop),
        web(.projects, .workshop), web(.map, .workshop), web(.atlas, .workshop), web(.security, .workshop), web(.packages, .workshop), web(.mac, .workshop),
    ]

    private static func screen(_ page: LibraryPage, _ title: String, _ symbol: String, _ words: String, _ group: Group, shown: Bool = false) -> LibraryScreen {
        LibraryScreen(page: page, title: title, symbol: symbol, words: words, group: group, isShownByDefault: shown)
    }

    private static func web(_ area: SjelWebArea, _ group: Group, shown: Bool = false) -> LibraryScreen {
        LibraryScreen(page: .web(area), title: area.title, symbol: area.symbol, words: area.words, group: group, isShownByDefault: shown)
    }
}

/// Every screen that the Library does not list. Choose moves a screen between this page and the Library.
struct MoreScreensPage: View {
    /// The page in Settings has only the switches.
    let inSettings: Bool
    @State private var isChoosing: Bool
    private let choice = ScreenChoice.shared

    init(inSettings: Bool = false) {
        self.inSettings = inSettings
        _isChoosing = State(initialValue: inSettings)
    }

    var body: some View {
        SjelGroupPage(hour: TodayClock.hour) {
            ForEach(LibraryScreen.Group.allCases, id: \.self) { group in
                let screens = LibraryScreen.all.filter { $0.group == group && (isChoosing || !$0.isShown) }
                if !screens.isEmpty {
                    SjelGroup(group.rawValue) {
                        ForEach(screens) { screen in
                            if isChoosing { toggle(screen) } else { LibraryRow(screen: screen) }
                        }
                    }
                }
            }
            if isChoosing {
                Text("The Library lists the screens that are on. The search finds all of them.")
                    .font(.footnote).foregroundStyle(SjelText.secondary).padding(.horizontal, SjelSpacing.xs)
            }
        }
        .animation(.smooth, value: isChoosing)
        .navigationTitle(isChoosing ? "Choose Screens" : "More Screens")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if !inSettings {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isChoosing ? "Done" : "Choose") { isChoosing.toggle() }.accessibilityIdentifier("sjel.screens.choose")
                }
            }
        }
    }

    private func toggle(_ screen: LibraryScreen) -> some View {
        Toggle(isOn: Binding { screen.isShown } set: { choice.show($0, screen.id, byDefault: screen.isShownByDefault) }) {
            Label(screen.title, systemImage: screen.symbol).symbolVariant(.fill)
        }
        .padding(.horizontal, SjelSpacing.m)
        .frame(minHeight: 52)
        .accessibilityIdentifier("sjel.screens.\(screen.id)")
    }
}

/// A row of the Library that opens its screen.
struct LibraryRow: View {
    let screen: LibraryScreen
    var value: String?

    var body: some View {
        NavigationLink(value: screen.page) { SjelGroupRow(screen.title, systemImage: screen.symbol, value: value) }
            .buttonStyle(.plain)
            .symbolVariant(.fill)
            .accessibilityIdentifier("sjel.library.\(screen.id)")
    }
}
