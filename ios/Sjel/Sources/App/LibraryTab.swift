import SjelKit
import SwiftUI

/// The fourth tab: a short, calm list. Each row opens a page. `LibraryScreen` says which pages it lists.
struct LibraryTab: View {
    let services: AppServices
    @Bindable var navigator: AppNavigator

    var body: some View {
        NavigationStack(path: $navigator.libraryPath) {
            LibraryView(services: services, picking: $navigator.pickingVault, present: { navigator.sheet = $0 })
                .navigationDestination(for: LibraryPage.self) { page in
                    switch page {
                    case .web(let area): WebAreaPage(area: area)
                    case .more: MoreScreensPage()
                    case .travel: TravelPage(services: services, navigator: navigator)
                    case .savedMap: SavedMapPage(services: services)
                    case .bike: VanMoofView(bike: services.bike, audioInUse: audioInUse)
                    case .places: PlacesPage(store: Vault.records).webPage(.places, doesMore: true)
                    case .place(let id): SavedPlacePage(id: id, store: Vault.records)
                    case .trip(let id): TripPage(id: id, trips: services.trips, tracker: services.tripTracker)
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
                    case .security: SecurityPage(model: services.projects).webPage(.security, doesMore: true)
                    case .tools: ToolsPage(model: services.tools)
                    case .tool(let name): ToolsPage(model: services.tools, open: name)
                    case .packages: PackagesPage(model: services.tools).webPage(.packages, doesMore: true)
                    case .repositories: RepositoriesPage(model: services.tools)
                    case .map(let id): MapPage(model: services.map, screen: services.mapScreen, open: { navigator.libraryPath.append($0) }, chosen: id).webPage(.map)
                    }
                }
        }
        .id(navigator.stacks[.library])
    }

    private var audioInUse: Bool {
        let soundscape = services.soundscape, night = services.sleep.phase
        return soundscape.isPlaying || soundscape.wakeChimeActive || soundscape.headphoneAlarmTargetDate != nil
            || (night != .idle && night != .morning)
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
            ForEach(LibraryScreen.Group.allCases, id: \.self) { group in
                let screens = LibraryScreen.listed().filter { $0.group == group && $0.isShown() }
                if !screens.isEmpty {
                    SjelGroup(group.rawValue) {
                        ForEach(screens) { LibraryRow(screen: $0, value: value($0.page)) }
                    }
                }
            }
            SjelGroup {
                NavigationLink(value: LibraryPage.more) { SjelGroupRow("More Screens", systemImage: "ellipsis.circle.fill") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sjel.library.more")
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

    /// What waits on a page, beside its name.
    private func value(_ page: LibraryPage) -> String? {
        let contents = services.vaultContents
        return switch page {
        case .goals: count(LifeGoals(services.plan.goals.records, tasks: []).focus.count).map { "\($0) in focus" }
        case .tasks: count(TaskLists(services.plan.tasks.records, now: TodayClock.now()).now.count)
        case .events: undecided
        case .inbox: contents.inboxCount.flatMap(count)
        case .reflect: due(services.reflect.dueVocabCount)
        case .gear: count(vault.gear.items.count)
        case .rooms: count(contents.flats.count)
        case .projects: services.projects.answer?.glance
        case .security: services.projects.answer?.security?.glance
        case .homelab: services.machines
        default: nil
        }
    }

    /// The events that wait for a verdict.
    private var undecided: String? {
        let open = services.plan.events.records.map { PlanEvent($0) }.count { $0.verdict == nil && !$0.isOver(TodayClock.now()) }
        return open > 0 ? "\(open) open" : nil
    }
    private func count(_ number: Int) -> String? { number > 0 ? "\(number)" : nil }
    private func due(_ number: Int) -> String? { number > 0 ? "\(sjelCount(number, "card")) due" : nil }
}

extension View {
    /// A button to the page of the web app that still does something better than this native one.
    /// - Parameter doesMore: it has something that this app has nowhere else, so Native Only keeps the button too.
    func webPage(_ area: SjelWebArea, doesMore: Bool = false) -> some View {
        toolbar {
            if doesMore || area.standIn == nil || !ScreenChoice.shared.isNativeOnly {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink { WebAreaPage(area: area) } label: { Label(area.title, systemImage: area.symbol) }
                        .accessibilityIdentifier("sjel.web.\(area.rawValue)")
                }
            }
        }
    }
}

/// One page of the web app as a page of this app. The tab bar stays, because the page has no menu of its own here.
struct WebAreaPage: View {
    let area: SjelWebArea

    var body: some View {
        SjelWebScreen(server: Vault.webApp, area: area).navigationTitle(area.title).toolbarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top, spacing: 0) {
                if area == .reading, let store = Vault.records { ReadingRefusals(store: store) }
            }
    }
}
