import CoreSpotlight
import QuickLook
import RoomsKit
import SjelKit
import SoundscapeKit
import SoundscapeUI
import SwiftUI

/// The app frame. It joins the tabs and takes what comes from outside: `sjel://` links, files, Spotlight and Handoff.
/// `AppNavigator` holds where the app is, `AppServices` what it runs.
struct AppShell: View {
    @AppStorage("sjel.appearance") private var appearance: SjelAppearance = .system
    @Environment(\.colorScheme) private var colorScheme
    @State private var services: AppServices
    @State private var navigator = AppNavigator()
    /// The PDF of a ticket, above the page whose link opened it.
    @State private var ticket: URL?
    @State private var ticketProblem: String?

    init(vault: Vault, soundscape: SoundscapePlayer) {
        _services = State(initialValue: AppServices(vault: vault, soundscape: soundscape))
    }

    private var soundscape: SoundscapePlayer { services.soundscape }

    private var showsMiniPlayerAccessory: Bool {
        navigator.tab != .soundscape && navigator.tab != .today && (soundscape.isPlaying || soundscape.hasRemainingSession)
    }

    private func open(_ route: SjelRoute) {
        services.plan.choose(ScreenChoice.shared.isNativeOnly ? route.nativeRecord : route)
        navigator.open(route, keepsBikePage: services.bike.progress != nil)
    }

    private func open(_ link: TicketLink) {
        do { ticket = try services.vault.ticketCopy(link) } catch { ticketProblem = error.localizedDescription }
    }

    var body: some View {
        outside(tabs)
            .accentColor(services.preferences.value.accentPreset.color(for: colorScheme))
            .environment(services.preferences)
            .modifier(AppLifecycle(services: services, navigator: navigator))
    }

    private var tabs: some View {
        TabView(selection: $navigator.tab) {
            Tab("Today", systemImage: "sun.max.fill", value: SjelTab.today) {
                TodayTab(services: services, navigator: navigator, open: open)
            }
            Tab("Map", systemImage: "map.fill", value: SjelTab.map) {
                MapTab(services: services)
            }
            Tab("Sound", systemImage: "waveform", value: SjelTab.soundscape) {
                SoundTab(services: services, navigator: navigator)
            }
            Tab("Library", systemImage: "square.stack.fill", value: SjelTab.library) {
                LibraryTab(services: services, navigator: navigator)
            }
            Tab(value: SjelTab.search, role: .search) {
                SearchTab(services: services, navigator: navigator)
            }
        }
        .tabViewSearchActivation(.searchTabSelection)
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: showsMiniPlayerAccessory) {
            SoundscapeMiniBar(player: soundscape, chromeStyle: .plain) {
                navigator.tab = .soundscape
            }
        }
        .preferredColorScheme(appearance.colorScheme)
        .onChange(of: ScreenChoice.shared.mix) { _, mix in if mix == .nativeOnly { navigator.leaveWebPages() } }
        .onAppear {
            services.loadSavedToday()
            // `--open-tab` takes the host of any `sjel://` link, for example `transit`.
            let args = ProcessInfo.processInfo.arguments
            if let index = args.firstIndex(of: "--open-tab"), args.indices.contains(index + 1),
               let url = URL(string: "\(SjelRoute.scheme)://\(args[index + 1])"), let route = SjelRoute(url: url) {
                open(route)
            }
        }
        .sheet(item: $navigator.sheet, onDismiss: navigator.sheetClosed) { sheet in
            AppSheetView(sheet: sheet, services: services, navigator: navigator)
                .environment(services.vault).environment(services.hold).environment(services.preferences).environment(services.plan)
                // A sheet does not take the accent of the page under it.
                .accentColor(services.preferences.value.accentPreset.color(for: colorScheme))
        }
        .fileImporter(isPresented: $navigator.pickingVault, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { services.chooseVault(url) }
        }
    }

    /// Links, files, Spotlight and Handoff.
    private func outside(_ content: some View) -> some View {
        content.onOpenURL { url in
            if url.isFileURL, url.pathExtension.lowercased() == "pkpass" {
                services.hold.run {
                    open(.transit)
                    navigator.sheet = .ticket(url)
                }
                return
            }
            if let link = TicketLink(url: url) { return services.hold.run { open(link) } }
            if let route = SjelRoute(url: url) { services.hold.run { open(route) } }
        }
        .quickLookPreview($ticket)
        .alert("No ticket", isPresented: Binding(get: { ticketProblem != nil }, set: { if !$0 { ticketProblem = nil } })) {
            Button("OK") {}
        } message: { Text(ticketProblem ?? "") }
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            guard let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
            if id.hasPrefix("learning:") {
                let cardID = String(id.dropFirst("learning:".count))
                if let card = services.reflect.learningCards.first(where: { $0.id == cardID }) {
                    services.reflect.selectCard(card)
                }
                services.hold.run { open(.reflect) }
            } else if id.hasPrefix("flat:") {
                let flat = String(id.dropFirst("flat:".count))
                // On a cold launch the Library may not have loaded yet.
                Task {
                    let root = services.vault.root
                    let flats = await services.vault.flatsAsync()
                    services.hold.run {
                        guard root == services.vault.root else { return }
                        navigator.openFlat(flat, in: flats)
                    }
                }
            }
        }
        .userActivity(SjelHandoff.activityType, element: navigator.tab) { _, activity in
            activity.isEligibleForHandoff = true
            let destination = navigator.handoffDestination
            activity.title = "Sjel — \(destination.rawValue.capitalized)"
            let mode = destination == .soundscape && services.sleep.phase == .idle && soundscape.canShareMode
                ? soundscape.mode.rawValue : nil
            activity.userInfo = SjelHandoff.makeUserInfo(destination: destination, soundscapeMode: mode)
        }
        .onContinueUserActivity(SjelHandoff.activityType, perform: continueHandoff)
        .alert("Move music from your Mac?", isPresented: Binding(
            get: { services.playbackLink.needsConfirmation }, set: { _ in }
        )) {
            Button("Move playback") { services.playbackLink.accept() }
            Button("Cancel", role: .cancel) { services.playbackLink.cancel() }
        } message: {
            Text("The Mac will pause. This iPhone will play through \(soundscape.routeStatus.outputName).")
        }
        .alert("Soundscape", isPresented: Binding(
            get: { services.playbackLink.message != nil }, set: { _ in }
        )) {
            Button("OK") { services.playbackLink.cancel() }
        } message: { Text(services.playbackLink.message ?? "") }
    }

    private func continueHandoff(_ activity: NSUserActivity) {
        let sleep = services.sleep, arrivalMonitor = services.arrivalMonitor
        if PlaybackLink.isMove(activity) {
            services.hold.run { navigator.showPlayer(nil) }
            services.playbackLink.request(activity, player: soundscape) {
                sleep.phase == .idle && !arrivalMonitor.isMonitoring
            }
            return
        }
        let destination = SjelHandoff.destination(from: activity.userInfo)
        if destination == .soundscape, sleep.phase == .idle, !arrivalMonitor.isMonitoring,
           let rawMode = SjelHandoff.soundscapeMode(from: activity.userInfo),
           let mode = SoundscapeMode(rawValue: rawMode) {
            soundscape.receiveSharedMode(mode)
        }
        if let route = destination?.route { services.hold.run { open(route) } }
    }
}
