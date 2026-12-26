import HomelabKit
import SjelKit
import SoundscapeKit
import SwiftUI

/// Everything that lives as long as the app: the player, the night, the Watch, health, trips, Today's data and sync.
/// The tabs read it. `AppLifecycle` says when it starts, refreshes and saves. `TodayContext.swift` holds what Today and the widgets show.
@MainActor @Observable
final class AppServices {
    let vault: Vault
    let soundscape: SoundscapePlayer
    let sleep = SleepCycleController(nightMarker: NightMarkerStore())
    let reflect = ReflectStore()
    let vaultContents = VaultContents()
    let health = HealthSync()
    let hold = NavigationHold()
    let arrivalMonitor = ArrivalMonitor()
    let playbackLink = PlaybackLink()
    /// Held here, so the connection survives when the Bike page closes.
    let bike = VanMoofBike()

    /// Unsaved input, held here because a link can replace the open sheet.
    let captureTray: CaptureTray
    let captureCamera: CaptureCamera
    let noteRecording = QuickNoteRecording()

    let trips = TripModel()
    let tripTracker: TripTracker
    private(set) var tripsLoadedAt: Date?
    /// Calendar, tasks and what needs the owner, from the homelab with a copy on this iPhone.
    let today: TodayFeedModel
    /// The tasks that were finished on this iPhone.
    let ticks: TaskTicks
    /// The answers to decisions that were given on this iPhone.
    let answers: DecisionAnswers
    /// The jobs of the homelab. Its page keeps them live.
    let queue: SavedAnswerModel<HomelabQueue>
    let queueControl: QueueControl?
    /// Projects, their updates and the security scan.
    let projects: SavedAnswerModel<HomelabProjects>
    /// Only their pages load these, because they are large and change rarely.
    let tools: SavedAnswerModel<HomelabTools>
    let map: SavedAnswerModel<HomelabMap>
    let search: SavedAnswerModel<HomelabSearch>
    /// The last Today, shown until the trip notes are read.
    private(set) var savedToday: SjelTodaySnapshot?
    /// The sound that just ended. Today asks how it went.
    var completedMode: SoundscapeMode?

    /// Created once the vault is known; see `startSync`.
    private(set) var sync: SjelSync?
    private let wristLink = WristLinkPhone()
    private let liveActivity = SoundscapeLiveActivityManager()

    init(vault: Vault, soundscape: SoundscapePlayer) {
        self.vault = vault
        self.soundscape = soundscape
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            captureTray = CaptureFixture.tray()
            captureCamera = CaptureFixture.camera()
            today = (TodayFixture.current ?? .full).model()
            // Each test starts without finished tasks.
            let name = "sjel-ui-ticks"
            UserDefaults.standard.removePersistentDomain(forName: name)
            ticks = TaskTicks(defaults: UserDefaults(suiteName: name) ?? .standard)
            let sample = SampleHomelabServer(isDown: TodayFixture.current == .offline), folder = URL.temporaryDirectory.appending(path: "sjel-ui-homelab")
            try? FileManager.default.removeItem(at: folder)
            if TodayFixture.current == .offline {
                // The copies of an hour ago.
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? sample.queue(now: .now - 3600).write(to: folder.appending(path: HomelabQueue.fileName))
                try? SampleHomelabServer.projects(now: .now - 3600).write(to: folder.appending(path: HomelabProjects.fileName))
            }
            func model<Answer: HomelabAnswer>() -> SavedAnswerModel<Answer> {
                SavedAnswerModel(SavedAnswer(server: SampleHomelabServer.address, folder: folder, send: sample.send))
            }
            (queue, projects, tools, map, search) = (model(), model(), model(), model(), model())
            queueControl = QueueControl(server: SampleHomelabServer.address, send: sample.send)
            answers = DecisionAnswers(DecisionControl(server: SampleHomelabServer.address, send: sample.send))
            // No request for the invented leg.
            tripTracker = TripTracker {
                BookedLegLiveStatus(code: $0.code, delayMin: 5, cancelled: false, platform: "4", platformChanged: false, zugbindungLifted: false)
            }
            return
        }
        #endif
        captureTray = CaptureTray()
        captureCamera = CaptureCamera()
        today = TodayFeedModel(Vault.webApp.map(SavedAnswer<TodayFeed>.shared))
        ticks = TaskTicks()
        // Names of projects and jobs stay in the app's own folder.
        func model<Answer: HomelabAnswer>() -> SavedAnswerModel<Answer> {
            SavedAnswerModel(Vault.webApp.map { app in
                SavedAnswer(server: app, folder: .applicationSupportDirectory.appending(path: "Homelab/\(app.host() ?? "app")-\(app.port ?? 443)"))
            })
        }
        (queue, projects, tools, map, search) = (model(), model(), model(), model(), model())
        queueControl = Vault.webApp.map { QueueControl(server: $0) }
        answers = DecisionAnswers(Vault.webApp.map { DecisionControl(server: $0) })
        tripTracker = TripTracker()
        // The copy of v2026.12.25, before the widgets shared it.
        try? FileManager.default.removeItem(at: .applicationSupportDirectory.appending(path: "Today"))
    }

    var knowsTrips: Bool { tripsLoadedAt != nil }

    // MARK: - Vault and trips

    func readVault() {
        vaultContents.reload(vault)
        reflect.sync(vault: vault)
    }

    func chooseVault(_ url: URL) {
        vault.choose(url)
        sync?.stop()
        sync = nil
        startSync()
        readVault()
        Task { await loadTrips() }
    }

    func loadSavedToday() {
        if !knowsTrips { savedToday = SjelTodaySnapshot.load() }
    }

    func loadTrips() async {
        // The copy shows at once. The homelab can take seconds to answer, or not answer at all.
        await trips.load(vault: vault)
        await showTrips()
        await trips.refresh()
        await showTrips()
    }

    private func showTrips() async {
        tripsLoadedAt = .now
        publishWidgetSnapshots()
        refreshRelevance()
        await tripTracker.follow(trips.booked)
    }

    func refreshRelevance() {
        RelevanceDonations.refresh(legs: trips.booked, sleep: sleep, player: soundscape)
    }

    /// Pull to refresh on Today.
    func refreshToday() async {
        vaultContents.reload(vault)
        async let trips: Void = loadTrips()
        async let homelab: Void = HomelabStore.shared.refresh()
        async let feed: Void = today.refresh()
        _ = await (trips, homelab, feed)
    }

    func refreshHomelabAndFeedIfOld() async {
        async let homelab: Void = HomelabStore.shared.refreshIfOld()
        async let feed: Void = today.refreshIfOld()
        _ = await (homelab, feed)
    }

    /// The state of the machines in a few words.
    var machines: String { board(at: TodayClock.now()).homelab.title }

    func refreshLibrary() async {
        async let jobs: Void = queue.refresh()
        async let projects: Void = projects.refresh()
        _ = await (jobs, projects)
    }

    func refreshLibraryIfOld() async {
        async let jobs: Void = queue.refreshIfOld()
        async let projects: Void = projects.refreshIfOld()
        _ = await (jobs, projects)
    }

    // MARK: - Sound, night and Watch

    func restoreArrivalMonitor() async {
        await arrivalMonitor.restoreIfNeeded { [soundscape, sleep] in
            HeadphoneAlarmView.triggerArrivalWake(soundscape: soundscape, sleep: sleep)
        }
    }

    /// Connects the night, the Watch and the player. Only the first call does something.
    func connectNightAndWatch() {
        guard sleep.backupAlarm == nil else { return }
        sleep.backupAlarm = AlarmKitBackup()
        wristLink.onHeart = { [soundscape, sleep] samples in
            for sample in samples { sleep.recordHeartRateSample(sample.bpm, at: sample.date) }
            soundscape.updateBiometrics(heartRateBpm: samples.last?.bpm, motionCadence: nil)
        }
        wristLink.onSoundscapeCommand = { [soundscape, reflect, vault] command in
            if command == "toggle" {
                soundscape.togglePlayPause()
            } else if command.hasPrefix("mode:"),
                      let nextMode = SoundscapeMode(rawValue: String(command.dropFirst(5))) {
                soundscape.mode = nextMode
                if !soundscape.isPlaying { soundscape.play() }
            } else if command.hasPrefix("mood:"),
                      let level = MoodLevel.from(label: String(command.dropFirst(5))) {
                reflect.logMood(vault: vault, mood: level, emotions: [], triggers: ["Watch"], note: "")
            }
        }
        wristLink.onStopFromWrist = { [soundscape, sleep] in
            if sleep.phase != .idle && sleep.phase != .morning {
                sleep.stop(player: soundscape)
            }
        }
        wristLink.attach(sleep)
        sleep.onDawnLevel = { DawnLight.shared.follow($0) }
        sendSoundscapeToWatch()
        soundscape.onSessionCompleted = { [weak self, vault, health] mode, duration, startedAt in
            let mins = max(1, Int((duration / 60).rounded()))
            VaultDailyLog.append(vault: vault, entry: "\(mode.title) (\(mins)m)")
            self?.completedMode = mode
            if mode == .meditate {
                Task {
                    await health.reader.saveMindfulSession(
                        start: startedAt,
                        end: startedAt.addingTimeInterval(duration)
                    )
                }
            }
        }
    }

    func sendSoundscapeToWatch() {
        wristLink.sendSoundscapeState(
            isPlaying: soundscape.isPlaying,
            modeRawValue: soundscape.mode.rawValue,
            modeTitle: soundscape.mode.title
        )
    }

    func updateLiveActivity() { liveActivity.sync(player: soundscape, sleep: sleep) }

    // MARK: - Sync

    /// Starts Mac and iPhone state sync through the vault (`SjelSync`), once the vault is chosen.
    /// UI tests sync with the fixture vault only: each launch starts with an empty sync folder,
    /// and `--ui-sync-peer` adds `SyncPeerFixture` as a second device.
    func startSync() {
        guard let root = vault.root else { return }
        if sync == nil {
            let player = soundscape, night = sleep, capturedRoot = root
            let transport = SyncFolderTransport(root: { capturedRoot },
                                                access: { url, body in try Vault.withAccess(root: url, body) })
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--ui-testing") {
                try? FileManager.default.removeItem(at: root.appending(path: SyncFolderTransport.folderName))
                #if targetEnvironment(simulator)
                // The nights of an earlier test must not mix with these. A real phone keeps its log.
                night.applySyncedHistory([])
                #endif
                // Today reads the nights at its own time, which a test can move.
                let now = TodayClock.now()
                if args.contains("--ui-sync-peer") { try? transport.write(SyncPeerFixture.file(now: now)) }
                #if DEBUG
                if !args.contains("--ui-sync-peer"), let nights = TodayFixture.current?.nights {
                    try? transport.write(SyncPeerFixture.file(now: now, nights: nights, isPlaying: false))
                }
                #endif
            }
            sync = SjelSync(transport: transport,
                            domains: SoundscapeSyncDomains.all(player: player, night: night),
                            live: { SoundscapeSyncDomains.live(player: player, night: night) })
        }
        sync?.start()
    }

    func saveBeforeSuspension() {
        publishWidgetSnapshots()
        // A playing iPhone keeps syncing, or the other devices stop showing it after 15 minutes.
        // A night needs no rewrites: its marker has an end.
        if sleep.phase != .idle && sleep.phase != .morning { sync?.stop() }
        syncBeforeSuspension()
    }

    /// The write leaves the main actor, so iOS must not suspend the app before it ends.
    private func syncBeforeSuspension() {
        guard let sync else { return }
        let time = BackgroundTime("Sjel sync")
        Task {
            await sync.syncAsync()
            time.end()
        }
    }
}
