import SjelKit
import SwiftUI

/// The fourth tab: everything that is kept, as one calm list. Each row opens a page.
struct LibraryTab: View {
    let services: AppServices
    @Bindable var navigator: AppNavigator

    var body: some View {
        NavigationStack(path: $navigator.libraryPath) {
            LibraryView(services: services, picking: $navigator.pickingVault, present: { navigator.sheet = $0 })
                .navigationDestination(for: LibraryPage.self) { page in
                    switch page {
                    case .web(let area): WebAreaPage(area: area)
                    case .inbox: InboxTriageView()
                    case .tasks: PlanTasksPage()
                    case .events: PlanEventsPage()
                    case .week: PlanWeekPage()
                    case .goals: PlanGoalsPage()
                    case .outfits: PlanOutfitsPage()
                    case .reflect: ReflectView(store: services.reflect, onStartBreathing: startBreathing)
                    case .gear: GearPage(present: { navigator.sheet = $0 })
                    case .gallery: GearGalleryView()
                    case .rooms: RoomsPage(contents: services.vaultContents, present: { navigator.sheet = $0 })
                    case .flat(let name): FlatRoomsHubView(flat: name)
                    case .homelab: HomelabPage()
                    case .projects: ProjectsPage(model: services.projects).webPage(.projects)
                    case .project(let name): ProjectPage(name: name, model: services.projects)
                    case .security: SecurityPage(model: services.projects).webPage(.security)
                    case .tools: ToolsPage(model: services.tools)
                    case .tool(let name): ToolsPage(model: services.tools, open: name)
                    case .packages: PackagesPage(model: services.tools).webPage(.packages)
                    case .repositories: RepositoriesPage(model: services.tools)
                    case .map(let id): MapPage(model: services.map, screen: services.mapScreen, open: { navigator.libraryPath.append($0) }, chosen: id).webPage(.map)
                    }
                }
        }
    }

    private func startBreathing() {
        let soundscape = services.soundscape
        soundscape.mode = .meditate
        navigator.soundscapePage = nil
        if !soundscape.isPlaying { soundscape.play() }
        navigator.tab = .soundscape
    }
}

private struct LibraryView: View {
    @Environment(Vault.self) private var vault
    let services: AppServices
    @Binding var picking: Bool
    let present: (AppSheet) -> Void

    var body: some View {
        let contents = services.vaultContents
        SjelGroupPage(hour: TodayClock.hour) {
            if vault.root == nil || vault.lastError != nil { VaultChoice(picking: $picking) }
            SjelGroup("Personal") {
                row("Goals", "scope", .goals, value: count(LifeGoals(services.plan.goals.records, tasks: []).focus.count).map { "\($0) in focus" })
                row("Tasks", "checkmark.circle.fill", .tasks, value: count(TaskLists(services.plan.tasks.records, now: TodayClock.now()).now.count))
                row("Events", "ticket.fill", .events, value: undecided)
                row("Inbox", "tray.fill", .inbox, value: contents.inboxCount.flatMap { $0 > 0 ? "\($0)" : nil })
                row("Journal and Study", "book.closed.fill", .reflect, value: due(services.reflect.dueVocabCount))
                HStack(spacing: SjelSpacing.s) {
                    row("Gear", "backpack.fill", .gear, value: count(vault.gear.items.count))
                    Divider().frame(height: 24)
                    NavigationLink(value: LibraryPage.gallery) {
                        Image(systemName: "square.grid.2x2").frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .accessibilityLabel("Gear Gallery")
                    .accessibilityIdentifier("sjel.library.gallery")
                }
                row("Outfits", "tshirt.fill", .outfits)
                row("Rooms", "square.split.bottomrightquarter.fill", .rooms, value: count(contents.flats.count))
                row(.people)
                row(.finance)
            }
            SjelGroup("Workshop") {
                row("Projects", "folder.fill", .projects, value: services.projects.answer?.glance)
                row("Tools", "wrench.and.screwdriver.fill", .tools)
                row("Packages", "shippingbox.fill", .packages)
                row("GitHub", "star.fill", .repositories)
                row("Map", "point.3.connected.trianglepath.dotted", .map(nil))
                row(.atlas)
            }
            SjelGroup("System") {
                row("Security", "shield.fill", .security, value: services.projects.answer?.security?.glance)
                row("Homelab", "server.rack", .homelab, value: services.machines)
                row(.mac)
            }
        }
        .navigationTitle("Library")
        .toolbarTitleDisplayMode(.inlineLarge)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { CaptureMenu(present: present) } }
        .refreshable {
            contents.reload(vault)
            await services.refreshLibrary()
        }
        .task { await services.refreshLibraryIfOld() }
    }

    /// The events that wait for a verdict.
    private var undecided: String? {
        let open = services.plan.events.records.map { PlanEvent($0) }.count { $0.verdict == nil && !$0.isOver(TodayClock.now()) }
        return open > 0 ? "\(open) open" : nil
    }
    private func count(_ number: Int) -> String? { number > 0 ? "\(number)" : nil }
    private func due(_ number: Int) -> String? { number > 0 ? "\(sjelCount(number, "card")) due" : nil }

    private func row(_ area: SjelWebArea) -> some View { row(area.title, area.symbol, .web(area)).symbolVariant(.fill) }

    private func row(_ title: String, _ symbol: String, _ page: LibraryPage, detail: String? = nil, value: String? = nil) -> some View {
        NavigationLink(value: page) { SjelGroupRow(title, detail: detail, systemImage: symbol, value: value) }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sjel.library.\(page.id)")
    }
}

extension View {
    /// A button to the page of the web app that still does something better than this native one.
    func webPage(_ area: SjelWebArea) -> some View {
        toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { WebAreaPage(area: area) } label: { Label(area.title, systemImage: area.symbol) }
                    .accessibilityIdentifier("sjel.web.\(area.rawValue)")
            }
        }
    }
}

/// One page of the web app as a page of this app. The tab bar stays, because the page has no menu of its own here.
struct WebAreaPage: View {
    let area: SjelWebArea

    var body: some View {
        SjelWebScreen(server: Vault.webApp, area: area).navigationTitle(area.title).toolbarTitleDisplayMode(.inline)
    }
}
