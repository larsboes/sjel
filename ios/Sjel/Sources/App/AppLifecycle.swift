import SjelKit
import SoundscapeKit
import SwiftUI

/// When the services start, refresh and save.
struct AppLifecycle: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    let services: AppServices
    let navigator: AppNavigator

    private var soundscape: SoundscapePlayer { services.soundscape }
    private var sleep: SleepCycleController { services.sleep }

    /// Two parts, because the compiler cannot type-check one long chain.
    func body(content: Content) -> some View { followsSound(followsApp(content)) }

    private func followsApp(_ content: some View) -> some View {
        content.onAppear {
            services.readVault()
            Task { await services.restoreArrivalMonitor() }
            services.connectNightAndWatch()
            services.alerts.follow(services.plan.tasks)
        }
        .task {
            guard !ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
            await services.health.sync(vault: services.vault, soundscape: soundscape)
        }
        // Replans widget relevance when Flow or the sleep night changes using already-loaded trips;
        // foreground transitions refresh trips via `loadTrips()`, which also refreshes relevance once.
        .task(id: "\(soundscape.isPlaying)|\(soundscape.flowCycle.isEnabled)|\(soundscape.flowCycle.isBreak)|\(sleep.phase)") {
            guard services.knowsTrips else { return }
            services.refreshRelevance()
        }
        .task(id: services.tripTracker.tracked?.leg?.id) { await services.tripTracker.keepCurrent() }
        .onChange(of: services.preferences.value) { if services.knowsTrips { services.publishWidgetSnapshots() } }
        .onChange(of: services.tripTracker.status) { if services.knowsTrips { services.publishWidgetSnapshots() } }
        // Each time the app comes to the front, Today reads the booked legs again. The homelab loads at most
        // every few minutes, and Today shows it only when a node needs you.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            async let trips: Void = services.loadTrips()
            async let homelabAndFeed: Void = services.refreshHomelabAndFeedIfOld()
            async let plan: Void = { await services.plan.sendShared(); await services.plan.refresh() }()
            _ = await (trips, homelabAndFeed, plan)
            // Today can stay open all morning.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(TodayFeedModel.retryAge * 2), tolerance: .seconds(10))
                guard !Task.isCancelled, navigator.tab == .today else { continue }
                await services.refreshHomelabAndFeedIfOld()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DeviceCalendar.changed).receive(on: RunLoop.main)) { _ in services.readDeviceCalendar() }
        .onChange(of: services.today.feed?.savedAt) { old, _ in
            // The first value is only the copy that the widgets have too.
            if old != nil || services.today.problem == nil { SjelWidgetStore.reloadNow() }
        }
        .onChange(of: navigator.tab) { _, tab in SectionUse.record("\(tab)") }
        .onChange(of: navigator.libraryPath) { old, path in
            if let page = path.last, page != old.last { SectionUse.record("library/\(page.id)") }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                services.reflect.sync(vault: services.vault)
                services.startSync()
            } else if phase == .background {
                services.saveBeforeSuspension()
                TaskAlerts.askForBackgroundTime()
            }
        }
        .task { services.startSync() }
        .environment(services.sync)
        .environment(services.trips)
        .environment(services.hold)
        .environment(services.plan)
    }

    /// The Live Activity and the Watch follow the player and the night.
    private func followsSound(_ content: some View) -> some View {
        content
            .onChange(of: soundscape.isPlaying) { _, _ in
                services.updateLiveActivity()
                services.sendSoundscapeToWatch()
            }
            .onChange(of: soundscape.soundTitle) { _, _ in
                services.updateLiveActivity()
                services.sendSoundscapeToWatch()
            }
            .onChange(of: soundscape.sessionEndDate) { _, _ in services.updateLiveActivity() }
            .onChange(of: soundscape.flowCycle) { _, _ in services.updateLiveActivity() }
            .onChange(of: soundscape.headphoneAlarmTargetDate) { _, _ in services.updateLiveActivity() }
            .onChange(of: soundscape.routeStatus) { _, _ in services.updateLiveActivity() }
            .onChange(of: sleep.phase) { _, _ in services.updateLiveActivity() }
            .onChange(of: sleep.plan?.target) { _, _ in services.updateLiveActivity() }
    }
}
