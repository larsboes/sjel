import LearningKit
import RoomsKit
import SoundscapeKit
import SoundscapeUI
import SwiftUI
import HomelabKit
import SjelKit

// Keep the scene ID stable for installed window restoration.
private let workspaceSceneID = "smiverk"
private let soundscapePopoutSceneID = "soundscape-popout"
private let settingsSceneID = "settings"
private let captureSceneID = "capture"

@main struct SjelApp: App {
    @NSApplicationDelegateAdaptor(SjelAppDelegate.self) private var appDelegate
    @State private var soundscape: SoundscapePlayer
    @State private var sleep: SleepCycleController
    @State private var sync: SjelSync
    @State private var preferences: SjelPreferencesStore
    @State private var sony = SonyHeadphonesController()
    @State private var updater: AppUpdateChecker
    @State private var learning = MacLearningStore()
    @State private var hotkeys = GlobalHotkeyManager()
    @AppStorage("smiverk.selectedTool") private var storedTool: SjelTool = .today
    @AppStorage("smiverk.popoutAlwaysOnTop") private var popoutAlwaysOnTop = false
    @AppStorage("sjel.appInventoryTab") private var appInventoryTab: AppInventoryView.Tab = .actionQueue
    @State private var media = MediaJob()
    @State private var navigator = SjelNavigator()
    @State private var radarDraft: AddRadarItemSheet.Prefill?
    @State private var securityAlertCount = 0
    @State private var securityDriftCount = 0
    @State private var didRegisterHotkeys = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    init() {
        let player = SoundscapePlayer()
        player.registerForIntents()
        let sleep = SleepCycleController(nightMarker: NightMarkerStore())
        _sleep = State(initialValue: sleep)
        let preferences = SjelPreferencesStore()
        _preferences = State(initialValue: preferences)
        let preferencesDomain = SyncDomain(
            key: SjelPreferences.syncKey,
            merge: .latest,
            read: { preferences.readCanonical() },
            apply: { preferences.applyCanonical($0) }
        )
        let sync = SjelSync(transport: SyncFolderTransport(root: { SjelPaths.vault }),
                            domains: SoundscapeSyncDomains.all(player: player, night: sleep) + [preferencesDomain],
                            live: { SoundscapeSyncDomains.live(player: player, night: sleep) })
        sync.start()
        _sync = State(initialValue: sync)
        _soundscape = State(initialValue: player)
        _updater = State(initialValue: AppUpdateChecker { build in
            if sleep.phase == .idle { player.prepareForUpdate(build: build) }
        })
        let build = Bundle.main.object(forInfoDictionaryKey: "SjelBuildID") as? String
        let args = ProcessInfo.processInfo.arguments
        let update = args.suffix(2).first == "--sjel-update" && args.last == build
        player.resumeAfterUpdate(build: update ? build.flatMap(UUID.init(uuidString:)) : nil)
    }

    private var selectedToolBinding: Binding<SjelTool?> {
        Binding(
            get: { storedTool },
            set: { if let next = $0 { storedTool = next } }
        )
    }

    private static let menuBarMark: NSImage? = {
        guard let image = Bundle.main.image(forResource: "MenuBarMarkTemplate") else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 22, height: 18)
        return image
    }()

    var body: some Scene {
        MenuBarExtra {
            MenuBarControlCenter(
                soundscape: soundscape,
                sleep: sleep,
                sony: sony,
                updater: updater,
                learning: learning,
                onOpenPopout: { openSoundscapePopout() },
                onOpenTool: { openTool($0) },
                onOpenSecurity: {
                    appInventoryTab = .actionQueue
                    openTool(.appsInventory)
                },
                onOpenWorkspace: { openTool(storedTool) },
                onSyncHealth: { syncHealthFromVault() },
                securityAlertCount: securityAlertCount,
                securityDriftCount: securityDriftCount
            )
            .sjelAccent()
            .environment(preferences)
            .onAppear {
                registerGlobalHotkeysIfNeeded()
                syncHealthFromVault()
                refreshSecurityAlerts()
                updater.checkForUpdates()
            }
        } label: {
            HStack(spacing: 4) {
                if let mark = Self.menuBarMark {
                    Image(nsImage: mark)
                } else {
                    Image(systemName: (soundscape.isPlaying || soundscape.wakeChimeActive)
                          ? "waveform.circle.fill" : "waveform.circle")
                }
                if soundscape.isPlaying, let endDate = soundscape.sessionEndDate, endDate > Date() {
                    Text(endDate, style: .timer)
                        .font(.caption.monospacedDigit())
                } else if soundscape.isPlaying || soundscape.wakeChimeActive {
                    Image(systemName: "waveform")
                        .font(.caption2)
                } else if updater.updateAvailable || updater.isUpdating {
                    Text("•")
                        .font(.caption.bold())
                }
            }
            // The menu bar label is the one view that appears at every launch.
            .task {
                registerGlobalHotkeysIfNeeded()
                restoreOpenScenes()
                while !Task.isCancelled {
                    let badge = await Self.loadSecurityBadge()
                    securityAlertCount = badge.alerts
                    securityDriftCount = badge.drift
                    try? await Task.sleep(for: .seconds(1800))
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window(sjelDisplayName, id: workspaceSceneID) {
            SjelWindow(
                soundscape: soundscape,
                sleep: sleep,
                sony: sony,
                updater: updater,
                learning: learning,
                tool: selectedToolBinding,
                appInventoryTab: $appInventoryTab,
                navigator: navigator,
                media: media,
                securityAlertCount: securityAlertCount,
                onOpenSecurity: { openSecurityTab() },
                onPopOutSoundscape: { openSoundscapePopout() }
            )
            .background { WorkspaceWindowRegistration(sceneID: workspaceSceneID, register: appDelegate.register) }
            .environment(sync)
            .environment(preferences)
            .onAppear {
                registerGlobalHotkeysIfNeeded()
                syncHealthFromVault()
                refreshSecurityAlerts()
                MacSpotlight.indexLearningCards(learning.cards)
                updater.checkForUpdates()
                NSApp.setActivationPolicy(.regular)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                syncHealthFromVault()
                refreshSecurityAlerts()
            }
            .task {
                while !Task.isCancelled {
                    let interval: Duration = NSApp.isActive ? .seconds(60) : .seconds(300)
                    try? await Task.sleep(for: interval)
                    guard !Task.isCancelled else { break }
                    syncHealthFromVault()
                    refreshSecurityAlerts()
                }
            }
            .sheet(item: $radarDraft) { draft in
                AddRadarItemSheet(prefill: draft) { _ in }
            }
            .onOpenURL { url in
                if let link = TicketLink(url: url) { open(link) }
                else if let route = SjelRoute(url: url) { open(route) }
                else if radarDraft == nil, let draft = AddRadarItemSheet.Prefill.readingLink(url) {
                    openWindow(id: workspaceSceneID)
                    NSApp.activate()
                    radarDraft = draft
                }
            }
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 1130, height: 790)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .toolbar) { PageZoomCommands() }

            CommandMenu("Soundscape") {
                Button(soundscape.isPlaying ? "Pause Soundscape" : "Play Soundscape") {
                    soundscape.togglePlayPause()
                }
                .keyboardShortcut(SjelShortcut.playPause.combination)

                Button("Pop Out Soundscape") {
                    openSoundscapePopout()
                }
                .keyboardShortcut(SjelShortcut.popOut.combination)

                Button(soundscape.flowCycle.isEnabled ? "Stop Flow 25/5" : "Start Flow 25/5") {
                    soundscape.toggleFlowCycle()
                }
                .keyboardShortcut(SjelShortcut.flow.combination)

                Button("Cycle Sony ANC Mode") {
                    cycleSonyANC()
                }
                .keyboardShortcut(SjelShortcut.cycleANC.combination)

                Divider()

                ForEach(Array(zip(SoundscapeMode.allCases, SjelShortcut.modes)), id: \.0.id) { mode, shortcut in
                    Button(mode.title) {
                        soundscape.mode = mode
                    }
                    .keyboardShortcut(shortcut.combination)
                }
            }

            CommandMenu("Workspace") {
                Button("New Task, Idea or Note") { openCapture() }.keyboardShortcut(SjelShortcut.capture.combination)
                Divider()
                ForEach(SjelTool.allCases.filter { !$0.info.leftOut.contains(.menu) && !$0.isLeftOut() }, id: \.self) { tool in
                    Button(tool.info.title) { openTool(tool) }.keyboardShortcut(tool.info.shortcut?.combination)
                }
                Divider()
                Button("Command Palette") {
                    NotificationCenter.default.post(name: .sjelTogglePalette, object: nil)
                }
                .keyboardShortcut(SjelShortcut.palette.combination)
            }
        }

        Window("Soundscape", id: soundscapePopoutSceneID) {
            SoundscapePopoutHUD(player: soundscape, night: sleep, alwaysOnTop: $popoutAlwaysOnTop)
                .sjelAccent()
                .environment(preferences)
                .environment(sync)
                .background { WorkspaceWindowRegistration(sceneID: soundscapePopoutSceneID, register: appDelegate.register) }
                .onAppear {
                    syncHealthFromVault()
                    NSApp.setActivationPolicy(.regular)
                }
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 440, height: 640)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .windowLevel(popoutAlwaysOnTop ? .floating : .normal)
        .onChange(of: soundscape.mode) { _, newMode in
            syncSonyANC(for: newMode)
        }
        .onChange(of: ScreenChoice.shared.mix) { _, mix in if mix == .nativeOnly { leaveWebPages() } }

        Window("Capture", id: captureSceneID) { MacCapturePanel().sjelAccent() }
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
            .windowStyle(.plain)
            .windowLevel(.floating)
            .windowResizability(.contentSize)
            .defaultWindowPlacement { content, context in
                let size = content.sizeThatFits(.unspecified), screen = context.defaultDisplay.visibleRect
                return WindowPlacement(CGPoint(x: screen.midX - size.width / 2, y: screen.minY + screen.height * 0.24), size: size)
            }

        Settings {
            MacSettingsView(preferences: preferences, openSonyHeadphones: { openTool(.sonyHeadphones) })
                .frame(width: 620, height: 720)
                .glassWindow()
                .environment(preferences)
                .background { WorkspaceWindowRegistration(sceneID: settingsSceneID, register: appDelegate.register) }
                .onAppear { NSApp.setActivationPolicy(.regular) }
        }
    }

    /// Reopens the windows that were open at the last quit. With none, Sjel stays in the menu bar.
    /// In UI test or explicit workspace launch mode (`--ui-testing` / `SJEL_OPEN_WORKSPACE=1`),
    /// opens the main workspace immediately so automated tests can inspect it without clicking the menu bar.
    private func restoreOpenScenes() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--ui-testing") || ProcessInfo.processInfo.environment["SJEL_OPEN_WORKSPACE"] == "1" {
            if let toolIndex = args.firstIndex(of: "--open-tool"),
               args.indices.contains(toolIndex + 1),
               let requested = SjelTool(rawValue: args[toolIndex + 1]) {
                openTool(requested)
            } else {
                openTool(.today)
            }
            return
        }
        for sceneID in appDelegate.takeScenesToRestore() {
            // A background update should not activate Sjel over the app in use.
            if sceneID == workspaceSceneID || sceneID == soundscapePopoutSceneID {
                openWindow(id: sceneID)
            }
        }
    }

    private func openCapture() {
        openWindow(id: captureSceneID)
        NSApp.activate()
    }

    private func openSoundscapePopout() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: soundscapePopoutSceneID)
        NSApp.activate()
    }

    private func openTool(_ tool: SjelTool) {
        guard tool != .systemPermissions else {
            NSApp.setActivationPolicy(.regular)
            openSettings()
            NSApp.activate()
            return
        }
        storedTool = tool
        NSApp.setActivationPolicy(.regular)
        openWindow(id: workspaceSceneID)
        NSApp.activate()
    }

    /// Opens a `sjel://` route in the window. Routes that only the iPhone shows open Today.
    private func open(_ route: SjelRoute) {
        switch route {
        case .media(let link): media.sharedLink = link
        case .capture: return openCapture()
        default: MacPlan.books.choose(ScreenChoice.shared.isNativeOnly ? route.nativeRecord : route)
        }
        navigator.open(route)
        NSApp.setActivationPolicy(.regular)
        openWindow(id: workspaceSceneID)
        NSApp.activate()
    }

    /// Also while the window is closed, so it does not reopen on a web page.
    private func leaveWebPages() {
        navigator.leaveWebPages(from: storedTool.info.route)
        guard storedTool.webArea != nil else { return }
        let place = navigator.current.macPlace
        if let tab = place.tab { appInventoryTab = tab }
        storedTool = place.tool
    }

    /// The ticket opens in its own app, and the window stays on the trip.
    private func open(_ link: TicketLink) {
        if let file = link.file(in: SjelPaths.vault), NSWorkspace.shared.open(file) { return }
        let alert = NSAlert()
        alert.messageText = "No ticket"
        alert.informativeText = link.missing
        alert.runModal()
    }

    private func openSecurityTab() {
        appInventoryTab = .security
        openTool(.appsInventory)
    }

    private func refreshSecurityAlerts() {
        Task {
            let badge = await Self.loadSecurityBadge()
            if securityAlertCount != badge.alerts { securityAlertCount = badge.alerts }
            if securityDriftCount != badge.drift { securityDriftCount = badge.drift }
        }
    }

    @concurrent
    private static func loadSecurityBadge() async -> (alerts: Int, drift: Int) {
        let decisions = SecurityDecisions.loadCached()
        guard let scan = decisions.scan else { return (decisions.badge, 0) }
        let drift = scan.teamIDChanges
            + scan.newPersistenceItems
            + scan.modifiedPersistenceItems
            + scan.newExposedListeners
            + scan.verdictAlerts
        return (decisions.badge, drift)
    }

    private func registerGlobalHotkeysIfNeeded() {
        guard !didRegisterHotkeys else { return }
        didRegisterHotkeys = true
        // Global ⌃⌥P: Play/Pause Soundscape
        hotkeys.register(id: 1, key: .p, modifiers: [.control, .option]) {
            soundscape.togglePlayPause()
        }
        // Global ⌃⌥A: Cycle Sony ANC
        hotkeys.register(id: 2, key: .a, modifiers: [.control, .option]) {
            cycleSonyANC()
        }
        // Global ⌃⌥N: a new task, idea or note over the app in use
        hotkeys.register(id: 3, key: .n, modifiers: [.control, .option]) {
            openCapture()
        }
    }

    private func syncHealthFromVault() {
        let url = SjelPaths.healthSnapshot
        Task.detached(priority: .utility) {
            guard let summary = HealthSnapshotCache.load(from: url) else { return }
            await MainActor.run {
                if soundscape.healthSummary?.updatedAt != summary.updatedAt {
                    soundscape.updateHealthSummary(summary)
                    soundscape.updateBiometrics(heartRateBpm: summary.restingHeartRate, motionCadence: nil)
                }
            }
        }
    }

    private func cycleSonyANC() {
        switch sony.ancMode {
        case .noiseCancelling: sony.ancMode = .ambient
        case .ambient: sony.ancMode = .off
        case .off: sony.ancMode = .noiseCancelling
        }
    }

    private func syncSonyANC(for mode: SoundscapeMode) {
        guard sony.isRFCOMMConnected, sony.autoSyncWithSoundscape else { return }
        switch mode {
        case .focus, .binaural, .study, .energize, .transit:
            if sony.ancMode != .noiseCancelling {
                sony.ancMode = .noiseCancelling
            }
        case .relax, .forest, .ocean:
            if sony.ancMode != .ambient {
                sony.ancMode = .ambient
            }
        default:
            break
        }
    }
}

private struct SoundscapePopoutHUD: View {
    @Bindable var player: SoundscapePlayer
    @Bindable var night: SleepCycleController
    @Binding var alwaysOnTop: Bool
    @State private var page: SoundscapePage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            SoundscapeView(player: player, night: night, page: $page, scrollsWhenNeeded: true,
                           handoffType: SjelHandoff.activityType, trailingHeaderInset: 38)
                .frame(minWidth: 380, minHeight: 540)

            Button {
                alwaysOnTop.toggle()
            } label: {
                Image(systemName: alwaysOnTop ? "pin.fill" : "pin")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(alwaysOnTop ? player.mode.accentColor : .secondary)
                    .padding(7)
                    .glassEffect(
                        alwaysOnTop ? .regular.tint(player.mode.accentColor.opacity(0.3)).interactive() : .regular.interactive(),
                        in: Circle()
                    )
            }
            .buttonStyle(.plain)
            .padding(.top, 12)
            .padding(.trailing, 14)
            .help(alwaysOnTop ? "Unpin floating window" : "Pin window always on top")
            .accessibilityLabel(alwaysOnTop ? "Unpin floating window" : "Pin window always on top")
            .accessibilityIdentifier("sjel.soundscape.pin")
        }
    }
}

/// View → Zoom. One size for all pages. The sidebar and the toolbar keep theirs.
private struct PageZoomCommands: View {
    static let key = "sjel.pageZoom"
    @AppStorage(key) private var zoom = 1.0

    var body: some View {
        step("Zoom In", .zoomIn, larger: true)
        step("Zoom Out", .zoomOut, larger: false)
        Button("Actual Size") { zoom = 1 }.keyboardShortcut(SjelShortcut.actualSize.combination).disabled(zoom == 1)
        Divider()
    }

    private func step(_ title: String, _ shortcut: SjelShortcut, larger: Bool) -> some View {
        let next = SjelPageZoom.next(after: zoom, larger: larger)
        return Button(title) { zoom = next }.keyboardShortcut(shortcut.combination).disabled(next == zoom)
    }
}

/// The main window. Its detail column is in `SjelWindowDetail.swift`, its ⌘K entries are in `SjelWindowPalette.swift`.
struct SjelWindow: View {
    @Bindable var soundscape: SoundscapePlayer
    let sleep: SleepCycleController
    @Bindable var sony: SonyHeadphonesController
    @Bindable var updater: AppUpdateChecker
    @Bindable var learning: MacLearningStore
    @Binding var tool: SjelTool?
    @Binding var appInventoryTab: AppInventoryView.Tab
    let navigator: SjelNavigator
    let media: MediaJob
    let securityAlertCount: Int
    /// Nodes with an alert after the last load. Sjel loads the homelab only when Today or Homelab opens.
    private var homelabAlertCount: Int {
        HomelabStore.shared.reports.filter { !$0.alerts.isEmpty }.count
    }
    let onOpenSecurity: () -> Void
    let onPopOutSoundscape: () -> Void
    @State private var showPalette = false
    @Environment(\.scenePhase) private var scenePhase
    private struct Share: Identifiable { let id: URL }
    @State private var share: Share?
    @State var paletteFlats: [RoomCatalog.FlatOption] = []
    @State var soundscapePage: SoundscapePage?
    @State var showWeeklySweep = false
    /// The tab each multi-tool row showed last, so the row reopens where you left it.
    @State private var lastTabByRow: [SjelTool: SjelTool] = [:]
    /// The Inventory tab to reopen from the toolbar's Inventory section.
    @AppStorage("sjel.lastInventoryTab") private var lastInventoryTab: AppInventoryView.Tab = .apps

    @AppStorage(PageZoomCommands.key) private var pageZoom = 1.0

    private var pageRoute: SjelRoute { .page(tool: tool ?? .today, tab: appInventoryTab) }

    private func apply(_ route: SjelRoute) {
        let place = route.macPlace
        if place.tool == .appsInventory { appInventoryTab = place.tab ?? lastInventoryTab }
        if route == .sleep { soundscapePage = .sleep }
        if tool != place.tool { tool = place.tool }
    }

    private var sidebarSelection: Binding<SjelTool?> {
        Binding {
            tool?.sidebarRow
        } set: { row in
            guard let row, row != tool?.sidebarRow else { return }
            tool = lastTabByRow[row].flatMap { $0.isLeftOut() ? nil : $0 } ?? row
        }
    }

    /// The tab switcher for a row with several tools. It sits in the window toolbar, above the tool's own controls.
    @ToolbarContentBuilder private var rowTabsToolbar: some ToolbarContent {
        if let tabs = tool?.sidebarRow.shownTabs(open: tool), !tabs.isEmpty {
            ToolbarItem(placement: .principal) {
                let picker = Picker("Section", selection: Binding {
                    tabs.first { $0.tool == tool && ($0.section == nil || $0.section == appInventoryTab.section) } ?? tabs[0]
                } set: { tab in
                    if let section = tab.section { appInventoryTab = section.tab ?? lastInventoryTab }
                    tool = tab.tool
                }) {
                    ForEach(tabs, id: \.self) { Text($0.title).tag($0) }
                }
                // The inspector column takes toolbar width. A menu keeps the sections reachable
                // instead of letting the segmented control fall into the toolbar overflow.
                Group {
                    if navigator.current.isDetail {
                        picker.pickerStyle(.menu)
                    } else {
                        picker.pickerStyle(.segmented)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("sjel.rowTabs")
            }
        }
    }

    @Environment(\.openSettings) var openSettings

    var body: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) {
                ForEach([SjelTool.today, .worldMap, .graph].filter { !$0.isLeftOut() || $0 == tool }, id: \.self) { sidebarRow($0) }
                ForEach(SjelTool.Group.allCases, id: \.self) { group in
                    // An open tool has its row, also when the owner hides it.
                    let rows = group.tools.filter { $0.sidebarRow == $0 && ($0.isShown() || $0 == tool?.sidebarRow) }
                    if !rows.isEmpty {
                        Section(group.rawValue) { ForEach(rows, id: \.self) { sidebarRow($0) } }
                    }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // Today and Soundscape show their own player controls.
                if tool != .soundscape && tool != .today {
                    SoundscapeMiniBar(player: soundscape) {
                        tool = .soundscape
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.24), value: tool)
            .navigationTitle(sjelDisplayName)
            .navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 280)
            .onChange(of: tool) { _, new in
                if let new {
                    lastTabByRow[new.sidebarRow] = new
                    SectionUse.record(new.rawValue)
                }
            }
            .onChange(of: appInventoryTab) { _, new in
                if new.isInventory { lastInventoryTab = new }
                SectionUse.record("appsInventory/\(new.rawValue)")
            }
        } detail: {
            // The update banner belongs to the detail column. On the whole split view it slides
            // under the sidebar and the window toolbar.
            Group { detail }
            .sjelPageZoom(tool?.zoomsItself != true)
            .environment(\.sjelPageZoom, pageZoom)
            .safeAreaBar(edge: .top, spacing: 0) {
                // Today has a toolbar button for a waiting update, so the bar does not push its panels down.
                if updater.shouldShowBanner, tool != .today || updater.isUpdating || updater.lastError != nil {
                    SjelUpdateBanner(updater: updater, isPrimary: tool != .today)
                }
            }
            .toolbar { rowTabsToolbar }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button("Back", systemImage: "chevron.backward") { navigator.goBack() }
                    .keyboardShortcut(SjelShortcut.back.combination)
                    .disabled(!navigator.canGoBack)
                    .help("Back (⌘[)")
                Button("Forward", systemImage: "chevron.forward") { navigator.goForward() }
                    .keyboardShortcut(SjelShortcut.forward.combination)
                    .disabled(!navigator.canGoForward)
                    .help("Forward (⌘])")
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    showPalette.toggle()
                } label: {
                    Label("Command Palette", systemImage: "magnifyingglass")
                }
                .help("Command Palette (⌘K)")
                .accessibilityIdentifier("sjel.toolbar.commandPalette")
            }
        }
        .sheet(isPresented: $showWeeklySweep) {
            WeeklySweepView(
                updater: updater,
                actions: DecisionQueueActions(
                    openActions: {
                        appInventoryTab = .actionQueue
                        tool = .appsInventory
                    },
                    openPhotos: { tool = .photoReview },
                    openProjects: {
                        appInventoryTab = .projects
                        tool = .appsInventory
                    }
                ),
                onOpenCalendar: { tool = .calendarReview }
            )
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active, let queue = SjelPaths.sharedItems { Task { await MacPlan.books.sendShared(queue) } }
        }
        .sheet(item: $share) { item in
            SharedItemSheet(text: "", link: item.id, hour: MacPlan.hour, save: MacPlan.share) {
                share = nil
            }
            .frame(width: 560, height: 360)
        }
        .overlay {
            if showPalette {
                Color.black.opacity(0.15)
                    .ignoresSafeArea()
                    .onTapGesture { showPalette = false }
                CommandPaletteView(actions: paletteActions, isPresented: $showPalette) { share = Share(id: $0) }
                    .padding(32)
            }
        }
        .task(id: showPalette) {
            guard showPalette else { return }
            let flats = await Task.detached(priority: .userInitiated) { RoomCatalog.discoverFlats() }.value
            if !Task.isCancelled { paletteFlats = flats }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sjelTogglePalette)) { _ in
            showPalette.toggle()
        }
        .userActivity(SjelHandoff.activityType, element: tool) { activeTool, activity in
            activity.title = "Sjel — \(activeTool.rawValue.capitalized)"
            activity.isEligibleForHandoff = true
            let destination = activeTool.info.handoff
            let mode = destination == .soundscape && sleep.phase == .idle && soundscape.canShareMode
                ? soundscape.mode.rawValue : nil
            activity.userInfo = SjelHandoff.makeUserInfo(destination: destination, soundscapeMode: mode)
        }
        .onContinueUserActivity(SjelHandoff.activityType) { activity in
            guard !PlaybackLink.isMove(activity) else { return }
            if SjelHandoff.destination(from: activity.userInfo) == .soundscape, sleep.phase == .idle,
               let rawMode = SjelHandoff.soundscapeMode(from: activity.userInfo),
               let mode = SoundscapeMode(rawValue: rawMode) {
                soundscape.receiveSharedMode(mode)
            }
            tool = SjelTool.tool(for: SjelHandoff.destination(from: activity.userInfo))
        }
        .environment(navigator)
        // A route opened from a link, Today, ⌘K or Back moves the window. A tool or tab you pick
        // by hand becomes the current route. Each side ignores a change that matches it.
        .onAppear {
            if navigator.opened { apply(navigator.current) } else { navigator.record(page: pageRoute) }
        }
        .onChange(of: navigator.current) { _, route in apply(route) }
        .onChange(of: soundscapePage) { _, page in
            // Without this, the sleep link would do nothing after a switch to Listen.
            if page != .sleep, navigator.current == .sleep { navigator.open(.soundscape) }
        }
        .onChange(of: pageRoute) { _, page in navigator.record(page: page) }
        .glassWindow()
    }

    private func sidebarRow(_ tool: SjelTool) -> some View {
        Label(tool.info.title, systemImage: tool.info.symbol)
            .modifier(SelectedRowText())
            .badge(sidebarBadge(tool))
            .tag(tool)
            .modifier(OptionalHelp(text: tool.info.help))
            .accessibilityIdentifier("sjel.sidebar.\(tool.info.name)")
    }

    private func sidebarBadge(_ tool: SjelTool) -> Text? {
        func count(_ number: Int) -> Text? { number > 0 ? Text(number, format: .number) : nil }
        return switch tool {
        case .soundscape: soundscape.isPlaying ? Text("Live") : (sony.isRFCOMMConnected ? Text(Image(systemName: "headphones")) : nil)
        case .appsInventory: count(securityAlertCount)
        case .homelab: count(homelabAlertCount)
        default: nil
        }
    }
}

/// The dark accent is light, so the system's white text is hard to read on a selected row. Without the focus, the row is grey
/// and keeps the text of the system.
private struct SelectedRowText: ViewModifier {
    @Environment(\.backgroundProminence) private var prominence
    func body(content: Content) -> some View {
        if prominence == .increased { content.foregroundStyle(SjelText.onAccent) } else { content }
    }
}

/// A tooltip only where there is one.
private struct OptionalHelp: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        if let text { content.help(text) } else { content }
    }
}

private struct SjelUpdateBanner: View {
    @Bindable var updater: AppUpdateChecker
    /// False on Today, which picks its own prominent button (`TodayPrimaryAction`).
    let isPrimary: Bool

    var body: some View {
        HStack(spacing: 10) {
            if updater.isUpdating {
                ProgressView()
                    .controlSize(.small)
                Text(updater.updatePhase ?? "Updating Sjel…")
                    .font(.callout.weight(.medium))
            } else if let err = updater.lastError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sjel update failed")
                        .font(.callout.weight(.semibold))
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                        .lineLimit(2)
                        .help(err)
                }
            } else {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text(updater.statusMessage ?? "Sjel update available")
                    .font(.callout.weight(.medium))
            }
            Spacer()
            if !updater.isUpdating {
                Button(updater.lastError != nil ? "Retry" : (updater.readyToInstall ? "Install & Relaunch" : "Rebuild & Relaunch")) {
                    updater.rebuildAndRelaunch()
                }
                // The banner is glass, so its buttons are not.
                .buttonStyle(FilledButtonStyle(isPrimary: isPrimary))
                .controlSize(.small)

                Button {
                    updater.dismissBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SjelText.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .help("Dismiss until the next change")
                .accessibilityLabel("Dismiss update banner")
            }
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.s)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
        .padding(.horizontal, SjelSpacing.l)
        .padding(.top, SjelSpacing.s)
    }
}
