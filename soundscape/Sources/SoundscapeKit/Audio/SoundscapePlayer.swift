import AppIntents
@preconcurrency import AVFoundation
import Foundation
import MediaPlayer
import Observation
import OSLog
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Main-actor player driving `AVAudioEngine` + `AVAudioSourceNode` with session timing,
/// circadian Adaptive mode, custom presets, Focus filter integration, and headphone-only wake guard.
@MainActor
@Observable
public final class SoundscapePlayer {
    public var mode: SoundscapeMode = .adaptive {
        didSet {
            // Choosing the mode under an own sound leaves that sound too.
            if oldValue != mode || (own != nil && !isRestoringState) {
                if !isRestoringState {
                    Self.playbackLog.notice("mode \(oldValue.rawValue, privacy: .public) -> \(self.mode.rawValue, privacy: .public)")
                }
                if !isRestoringState { offerUndo(of: oldValue) }
                heldChord = nil
                ownID = nil
                if own != nil { own = nil }
                comparison.close()
                if arrival != nil { arrival = nil }
                if coast != nil { coast = nil }
                if mode != .bedside {
                    lastBranchByAnchor[mode.anchor] = mode
                }
                if !isRestoringState {
                    if mode == .adaptive {
                        params = CircadianProfile.current(health: healthSummary).params
                    } else {
                        params = personalProfile.tunedParams(for: mode, health: healthSummary)
                    }
                    if layerMix.isCustomActive || layerMix.detail != nil {
                        layerMix = baseMix
                    }
                }
                syncKernel()
                syncSpatialNode()
                updateNowPlaying()
                savePlayerState()
            }
        }
    }

    public private(set) var lastBranchByAnchor: [SoundscapeAnchor: SoundscapeMode] = [:]

    public var activeAnchor: SoundscapeAnchor {
        mode.anchor
    }

    /// Switches to an intent anchor, restoring the user's most recent branch within that anchor.
    public func selectAnchor(_ anchor: SoundscapeAnchor) {
        if anchor == activeAnchor { return }
        let target = lastBranchByAnchor[anchor] ?? anchor.defaultMode
        mode = target
    }

    /// Only the headphone, noise color and modulation settings carry across modes.
    package var baseMix: SoundscapeLayerMix {
        SoundscapeLayerMix(
            binauralEnabled: layerMix.binauralEnabled,
            binauralLevel: layerMix.binauralLevel,
            binauralCarrierHz: layerMix.binauralCarrierHz,
            binauralBeatHz: layerMix.binauralBeatHz,
            noiseSpectrum: layerMix.noiseSpectrum,
            amEnabled: layerMix.amEnabled,
            amRateHz: layerMix.amRateHz,
            amDepth: layerMix.amDepth
        )
    }

    /// Seeds custom layer sliders from the active mode so adding a "+ Layer" chip preserves the current sound.
    public func seedCustomMixFromCurrentModeIfNeeded() {
        guard !layerMix.isCustomActive else { return }
        var seeded = baseMix
        seeded.isCustomActive = true
        seeded.detail = layerMix.detail
        switch mode {
        case .rain:
            seeded.rain = 0.72
            seeded.droplets = 0.25
            seeded.harmonics = 0.35
        case .ocean:
            seeded.ocean = 0.75
            seeded.harmonics = 0.38
        case .forest:
            seeded.wind = 0.62
            seeded.harmonics = 0.55
        case .fireplace:
            seeded.fire = 0.72
            seeded.harmonics = 0.35
        case .brownNoise:
            seeded.brownNoise = 0.80
            seeded.harmonics = 0.16
        default: break
        }
        layerMix = seeded
    }

    public var bedsideRoom: BedsideRoom = .warmRain {
        didSet { syncKernel(); savePlayerState() }
    }

    public var params: SoundscapeParams = SoundscapeMode.adaptive.defaultParams {
        didSet { syncKernel(); savePlayerState() }
    }

    public var layerMix: SoundscapeLayerMix = SoundscapeLayerMix() {
        didSet { syncKernel(); syncSpatialNode(); savePlayerState() }
    }

    public var biometricContext: BiometricContext = BiometricContext() {
        didSet { syncKernel() }
    }

    public var meditation: MeditationSettings = MeditationSettings() {
        didSet {
            if !meditation.enabled || !meditation.hapticsEnabled {
                breathHaptics.stop()
            }
            if !meditation.enabled {
                breathState = nil
                lastBreathPhase = nil
            }
            if meditation.pattern != oldValue.pattern {
                lastBreathPhase = nil
                breathHaptics.stop()
            }
            updateTickLoop()
            savePlayerState()
        }
    }
    public private(set) var breathState: BreathFrame?
    /// Called when a timed session finishes (mode, durationSeconds, startedAt).
    public var onSessionCompleted: ((SoundscapeMode, TimeInterval, Date) -> Void)?

    public private(set) var flowCycle: FlowCycleState = FlowCycleState()

    public var volume: Double = 0.78 {
        didSet { syncKernel(); savePlayerState() }
    }

    /// Multiplies the output level; the night uses it to settle to a quiet bed and to ramp up at dawn.
    public var levelMultiplier: Double = 1.0 {
        didSet {
            guard oldValue != levelMultiplier else { return }
            syncKernel()
        }
    }

    /// 0...1 escalation of the alarm chime started by `startAlarm()`.
    public var alarmLevel: Double = 0 {
        didSet {
            guard oldValue != alarmLevel else { return }
            syncKernel()
        }
    }

    /// False while sleep mode suppresses the player canvas; the tick loop then drops visualizer polling.
    public var visualsActive: Bool = true {
        didSet {
            guard visualsActive != oldValue else { return }
            syncKernel()
            updateTickLoop(restart: visualsWanted)
        }
    }

    /// True while the app is in the background or hidden. Nothing can show the visualizer then.
    private var isInBackground = false {
        didSet {
            guard isInBackground != oldValue else { return }
            syncKernel()
            updateTickLoop(restart: visualsWanted)
        }
    }

    /// Reference count of currently visible visualizer/mini-orb views.
    /// `visualsWanted` stays false until a visualizer view actually appears, so background/Widget/Today
    /// playback never spins up 15 Hz polling or the FFT band analyser.
    private var visibleVisualizerCount = 0

    public func beginVisualizing() {
        let wasWanted = visualsWanted
        visibleVisualizerCount += 1
        if visualsWanted != wasWanted {
            syncKernel()
            updateTickLoop(restart: true)
        }
    }

    public func endVisualizing() {
        let wasWanted = visualsWanted
        visibleVisualizerCount = max(0, visibleVisualizerCount - 1)
        if visualsWanted != wasWanted {
            syncKernel()
            updateTickLoop()
        }
    }

    /// The tick loop and the kernel analyser do visual work only while a visualizer is visibly mounted.
    var visualsWanted: Bool {
        visualsActive && !isInBackground && visibleVisualizerCount > 0
    }

    /// True only when MainActor ticks have real work (visualizer polling, timer, alarm, transit arrival, or breathwork).
    var needsTickLoop: Bool {
        if headphoneAlarmTargetDate != nil { return true }
        guard isPlaying else { return false }
        return visualsWanted
            || session.durationSeconds != nil
            || arrival != nil
            || meditation.enabled
    }

    var isTickLoopRunning: Bool { tickTask != nil }

    public private(set) var isPlaying: Bool = false
    public private(set) var session = SoundscapeSession() {
        didSet {
            let hasRemaining = session.remainingSeconds != nil
            if hasRemaining != hasRemainingSession {
                hasRemainingSession = hasRemaining
            }
        }
    }
    /// True while a timed session has remaining time, without invalidating observers on every 1s tick.
    public private(set) var hasRemainingSession: Bool = false
    /// Stable end date of the active timed session so menu bar/header timers can use `Text(date, style: .timer)` without 15 Hz view invalidations.
    public private(set) var sessionEndDate: Date?
    public private(set) var lastCompletedPreset: SavedSessionPreset?
    package private(set) var heldChord: UInt16?
    package private(set) var discardedMix: DiscardedMix?
    @ObservationIgnored private var undoTask: Task<Void, Never>?
    package let comparison = ListeningComparison()
    package var coast: CoastalMix? {
        didSet {
            if oldValue == nil && coast != nil { seekMusic(.init()) }
            syncKernel()
            savePlayerState()
        }
    }
    /// The own sound that plays in place of the mode. Nil plays the mode.
    package var own: OwnSound? {
        didSet {
            guard own != oldValue else { return }
            if oldValue == nil { seekMusic(.init()) }
            syncKernel()
            savePlayerState()
        }
    }
    /// The saved sound that `own` came from. Nil while it is not saved.
    package private(set) var ownID: UUID?
    private var looks: [SoundscapeMode: MotionLook] = [:]

    /// The scene of the sound that plays, saved for each sound.
    package var look: MotionLook {
        get { own?.look ?? look(for: mode) }
        set {
            guard own != nil else {
                looks[mode] = newValue
                return savePlayerState()
            }
            own?.look = newValue
            // The picture is a setting like the ones of a mode. Only the parts wait for **Save changes**.
            if let ownID, ownPreset?.own?.look != newValue { changePreset(ownID) { $0.own?.look = newValue } }
        }
    }

    /// The scene of a mode, also while another sound plays.
    package func look(for mode: SoundscapeMode) -> MotionLook { looks[mode] ?? MotionLook(for: mode) }

    /// Gives every mode this scene. `automatic` gives each one its own again. The own sounds keep theirs.
    package func setSceneOfAllModes(_ scene: MotionScene) {
        for mode in SoundscapeMode.allCases {
            var look = look(for: mode)
            look.scene = scene
            looks[mode] = look
        }
        savePlayerState()
    }

    package var arrival: Date? {
        didSet {
            syncKernel()
            updateTickLoop()
        }
    }
    private var startPosition = MusicPosition()
    private var musicRevision: UInt64 = 0

    private func seekMusic(_ position: MusicPosition) {
        startPosition = position
        musicRevision &+= 1
    }

    package var musicPosition: MusicPosition { kernel?.position ?? startPosition }
    package var coastalOpening: Double? {
        coast?.window(progress: session.durationSeconds == nil ? nil : session.progress)
    }
    public private(set) var customPresets: [SoundscapeCustomPreset] = []
    /// Set while the saved mixes exist but cannot be read. Nothing is saved or synced then, and the file stays as it is.
    public private(set) var presetsProblem: String?
    @ObservationIgnored private var presetsAreLoaded = false
    public private(set) var routeStatus = AudioRouteStatus()
    public private(set) var visualSnapshot = AudioVisualSnapshot()
    public private(set) var healthSummary: HealthSleepSummary?
    public private(set) var personalProfile = PersonalSoundscapeProfile()
    /// False while the saved profile exists but cannot be read. Changes then last until the app closes.
    @ObservationIgnored private var profileIsLoaded = false
    public private(set) var lastError: String?
    public var pinnedModes: [SoundscapeMode] = [.adaptive, .focus, .study, .ocean, .fireplace, .sleep] {
        didSet { savePinnedModes() }
    }

    /// Curated quick-switch modes: pinned modes (excluding bedside) with the active mode guaranteed visible.
    public var quickModes: [SoundscapeMode] {
        var list = pinnedModes.filter { $0 != .bedside }
        if !list.contains(mode) && mode != .bedside {
            list.insert(mode, at: min(1, list.count))
        }
        return list
    }

    /// Spatial room acoustics preset (backed by `PHASEEngine` & `AVAudioUnitReverb` on headphones).
    /// Automatically bypassed whenever stereo binaural entrainment is active to prevent L/R cross-bleed.
    public var spatialRoomPreset: SpatialRoomPreset = .off {
        didSet {
            if spatialRoomPreset != .off {
                lastNonOffSpatialPreset = spatialRoomPreset
            }
            syncSpatialNode()
            savePlayerState()
        }
    }

    private var lastNonOffSpatialPreset: SpatialRoomPreset = .warmStudio

    /// Backward-compatible toggle for spatial room acoustics (`spatialRoomPreset != .off`).
    public var spatialAudioEnabled: Bool {
        get { spatialRoomPreset != .off }
        set { spatialRoomPreset = newValue ? lastNonOffSpatialPreset : .off }
    }

    /// True when the independent stereo binaural layer is enabled and verified on a stereo headphone route.
    public var isBinauralActive: Bool {
        layerMix.binauralEnabled && routeStatus.isStereoHeadphones
    }

    /// Current deterministic spatial-acoustics decision (preset + headphone + binaural-exclusivity gating).
    public var spatialAcousticDecision: SpatialAcousticDecision {
        SpatialAcousticDecision.resolve(
            requestedPreset: spatialRoomPreset,
            isHeadphones: routeStatus.isHeadphones,
            isBinauralActive: isBinauralActive,
            isPlaying: isPlaying
        )
    }

    /// True when spatial audio is enabled and headphones are the active output route.
    /// Bypassed while the stereo binaural layer is active so reverb/PHASE never cross-bleed L/R carriers.
    public var spatialAudioActive: Bool {
        spatialAcousticDecision.isSpatialActive
    }

    /// True when the underlying `PHASEEngine` acoustic scene is actively running.
    public var isPHASESpatialRunning: Bool {
        spatialController.isEngineRunning
    }

    /// Registers this player instance with `AppDependencyManager` so `AppIntents` resolve it directly.
    public func registerForIntents() {
        AppDependencyManager.shared.add(dependency: self)
    }

    // Headphone Alarm state
    public private(set) var headphoneAlarmTargetDate: Date?
    public private(set) var wakeChimeActive: Bool = false
    public private(set) var wakeGuardBlockedReason: String?

    public var circadianProfile: CircadianProfile {
        CircadianProfile.current(health: healthSummary)
    }

    public var circadianPhaseName: String {
        circadianProfile.phaseName
    }

    public var personalSuggestion: PersonalSuggestion {
        personalProfile.suggestion(health: healthSummary)
    }

    public var headphoneAlarmRemainingSeconds: TimeInterval? {
        guard let target = headphoneAlarmTargetDate else { return nil }
        return max(0, target.timeIntervalSinceNow)
    }

    private var engine: AVAudioEngine?
    private var spatialReverb: AVAudioUnitReverb?
    private var loadedReverbPreset: AVAudioUnitReverbPreset?
    private let spatialController = PHASESpatialController()
    private let breathHaptics = BreathworkHaptics()
    private let presetStore: SoundscapePresetStore
    private let sharedStore: SoundscapeSharedStore
    private let profileStore: PersonalSoundscapeProfileStore
    private let defaults: UserDefaults
    private var isRestoringState = false
    private var kernel: SoundscapeKernel?
    private var tickTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?
    private var idleStopTask: Task<Void, Never>?
    private var lastTickDate: Date?
    /// Session time not yet in `session`. Views read `session`, so it changes once a second, not on each tick.
    @ObservationIgnored private var unpublishedSeconds: TimeInterval = 0
    private var sessionStartedAt: Date?
    /// The own sound that a Flow break interrupts. It returns with the next focus block.
    @ObservationIgnored private var flowSound: (sound: OwnSound, id: UUID?, mode: SoundscapeMode)?
    private var breathElapsed: TimeInterval = 0
    private var lastBreathPhase: BreathPhase?
    private var lastIntervalBellIndex: Int = 0
    private var bellTriggerCount: UInt32 = 0
    private var bellPitchHz: Float = 432.0
    private var lastShared: SoundscapeSharedSnapshot?
    private var artworkCache: [SoundscapeMode: MPMediaItemArtwork] = [:]
    private let observerBag = NotificationBag()
    private var lastSessionKernelSync = Date.distantPast
    #if os(macOS)
    private var macRouteObserver: MacAudioRouteObserver?
    #endif

    private final class NotificationBag: @unchecked Sendable {
        private var tokens: [NSObjectProtocol] = []
        func add(_ token: NSObjectProtocol) { tokens.append(token) }
        deinit {
            for token in tokens {
                NotificationCenter.default.removeObserver(token)
            }
        }
    }

    public init(
        presetStore: SoundscapePresetStore = SoundscapePresetStore(),
        sharedStore: SoundscapeSharedStore = SoundscapeSharedStore(),
        profileStore: PersonalSoundscapeProfileStore = PersonalSoundscapeProfileStore(),
        defaults: UserDefaults = .standard
    ) {
        self.presetStore = presetStore
        self.sharedStore = sharedStore
        self.profileStore = profileStore
        self.defaults = defaults
        if defaults === UserDefaults.standard { SoundscapeStorage.checkNotTesting("SoundscapePlayer with UserDefaults.standard") }
        self.healthSummary = sharedStore.load().healthSummary
        loadPresets()
        loadProfile()
        restorePlayerState()
        if self.mode == .adaptive && self.personalProfile.autoPersonalize {
            self.params = CircadianProfile.current(health: self.healthSummary).params
        }
        refreshAudioRoute()
        setupRemoteCommands()
        observeRouteChanges()
        observeInterruptions()
    }

    public func togglePlayPause(caller: String = #fileID, line: UInt = #line) {
        if wakeChimeActive {
            stopWakeChime()
            return
        }
        if isPlaying {
            pause(caller: caller, line: line)
        } else {
            play(caller: caller, line: line)
        }
    }

    #if os(macOS)
    public func prepareForUpdate(build: UUID) {
        defaults.removeObject(forKey: PlaybackHandoff.key)
        guard isPlaying, !wakeChimeActive, headphoneAlarmTargetDate == nil, alarmLevel == 0,
              mode != .bedside, !flowCycle.isEnabled, !session.dawnEnabled, levelMultiplier == 1,
              let output = MacAudioRoute.currentOutput(), routeStatus == MacAudioRoute.currentStatus() else { return }
        advanceSessionClock(publish: true)
        guard !session.isFinished else { return }
        savePlayerState()
        PlaybackHandoff(build: build, capturedAt: Date(), output: output, mode: mode,
                        volume: volume, session: session, heldChord: heldChord,
                        cursor: musicPosition, arrival: arrival).save(to: defaults)
    }

    public func resumeAfterUpdate(build: UUID?) {
        guard let saved = PlaybackHandoff.take(from: defaults, build: build, output: MacAudioRoute.currentOutput()),
              !isPlaying, saved.mode == mode, saved.volume == volume else { return }
        session = saved.session
        if let position = saved.cursor, position.isValid { seekMusic(position) }
        arrival = mode == .transit ? saved.arrival : nil
        heldChord = mode.supportsHold ? saved.heldChord : nil
        startPlayback(resuming: true)
    }
    #endif

    /// `caller` and `line` go to the `playback` log, so an unexpected start can be traced:
    /// `/usr/bin/log show --last 1h --predicate 'subsystem == "io.github.larsboes.sjel" AND category == "playback"'`.
    public func play(caller: String = #fileID, line: UInt = #line) {
        Self.playbackLog.notice("play \(self.mode.rawValue, privacy: .public) from \(caller, privacy: .public):\(line)")
        startPlayback(resuming: false)
    }

    private static let filesLog = Logger(subsystem: "io.github.larsboes.sjel", category: "files")
    static let playbackLog = Logger(subsystem: "io.github.larsboes.sjel", category: "playback")

    private func startPlayback(resuming: Bool) {
        idleStopTask?.cancel()
        idleStopTask = nil
        if session.isFinished {
            if coast != nil || own != nil { seekMusic(.init()) }
            session.elapsedSeconds = 0
        }
        guard startAudioEngine() else { return }
        isPlaying = true
        lastTickDate = Date()
        unpublishedSeconds = 0
        refreshSessionEndDate()
        if resuming, mode == .meditate, meditation.intervalBellMinutes > 0 {
            lastIntervalBellIndex = Int(session.elapsedSeconds / Double(meditation.intervalBellMinutes * 60))
        }
        if !resuming {
            changeProfile { $0.recordModePlay(mode) }
        }
        syncKernel()
        syncSpatialNode()
        updateTickLoop()
        updateNowPlaying()
    }

    public func pause(caller: String = #fileID, line: UInt = #line) {
        Self.playbackLog.notice("pause \(self.mode.rawValue, privacy: .public) from \(caller, privacy: .public):\(line)")
        advanceSessionClock(publish: true)
        isPlaying = false
        sessionEndDate = nil
        breathHaptics.stop()
        updateTickLoop()
        syncKernel()
        syncSpatialNode()
        updateNowPlaying()
        scheduleIdleEnginePause()
    }

    private func refreshSessionEndDate() {
        if isPlaying, let remaining = session.remainingSeconds, remaining > 0 {
            sessionEndDate = Date().addingTimeInterval(remaining)
        } else {
            sessionEndDate = nil
        }
    }

    /// Stops CoreAudio IOThread after the kernel's 180ms fade-to-silence completes so idle CPU is 0%.
    private func scheduleIdleEnginePause() {
        idleStopTask?.cancel()
        idleStopTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, !Task.isCancelled, !self.isPlaying, !self.wakeChimeActive else { return }
            self.engine?.pause()
        }
    }

    public func startTimedSession(minutes: Int, dawnEnabled: Bool = false) {
        let duration = TimeInterval(max(1, minutes) * 60)
        session = SoundscapeSession(durationSeconds: duration, elapsedSeconds: 0, dawnEnabled: dawnEnabled)
        if coast != nil || own != nil { seekMusic(.init()) }
        sessionStartedAt = Date()
        lastIntervalBellIndex = 0
        breathElapsed = 0
        lastBreathPhase = nil
        lastCompletedPreset = SavedSessionPreset(
            mode: mode,
            bedsideRoom: bedsideRoom,
            params: params,
            durationSeconds: duration,
            dawnEnabled: dawnEnabled,
            own: own,
            ownID: ownID
        )
        play()
        if mode == .meditate && meditation.enabled {
            ringMeditationBell(pitch: 432.0)
        }
    }

    public func ringMeditationBell(pitch: Float = 432.0) {
        bellPitchHz = pitch
        bellTriggerCount &+= 1
        syncKernel()
    }

    public func clearTimer() {
        session = SoundscapeSession(durationSeconds: nil, elapsedSeconds: 0, dawnEnabled: false)
        sessionEndDate = nil
        updateTickLoop()
        syncKernel()
        updateNowPlaying()
    }

    public func repeatLastSession() {
        guard let saved = lastCompletedPreset else { return }
        mode = saved.mode
        if coast != nil { seekMusic(.init()) }
        bedsideRoom = saved.bedsideRoom
        params = saved.params
        if let sound = saved.own { playOwn(sound, id: saved.ownID) }
        session = SoundscapeSession(
            durationSeconds: saved.durationSeconds,
            elapsedSeconds: 0,
            dawnEnabled: saved.dawnEnabled
        )
        play()
    }

    public func resetParamsToModeDefault() {
        params = mode.defaultParams
    }

    public func setAutoPersonalize(_ enabled: Bool) {
        changeProfile { $0.autoPersonalize = enabled }
    }

    public func applyPersonalSuggestion() {
        let suggestion = personalSuggestion
        mode = suggestion.mode
        params = suggestion.params
        if !isPlaying {
            play()
        }
    }

    public func saveSculptedPreference() {
        changeProfile { $0.recordParamPreference(params, for: mode) }
    }

    public func updateBiometrics(heartRateBpm: Double?, motionCadence: Double?) {
        biometricContext = BiometricContext(heartRateBpm: heartRateBpm, motionCadence: motionCadence)
    }

    public func toggleFlowCycle() {
        if flowCycle.isEnabled {
            flowCycle = FlowCycleState(isEnabled: false)
            clearTimer()
        } else {
            startFlowCycle(focusMinutes: 25, breakMinutes: 5)
        }
    }

    public func startFlowCycle(focusMinutes: Int, breakMinutes: Int) {
        flowCycle = FlowCycleState(
            isEnabled: true,
            isBreak: false,
            completedFocusBlocks: 0,
            focusMinutes: focusMinutes,
            breakMinutes: breakMinutes
        )
        if mode == .sleep || mode == .bedside {
            mode = .focus
        }
        startTimedSession(minutes: focusMinutes)
    }

    package var canCompare: Bool {
        mode.supportsCoast && own == nil && !isPlaying && !wakeChimeActive && headphoneAlarmTargetDate == nil && visualsActive
    }

    package func prepareComparison() async {
        guard canCompare else { return }
        await comparison.prepare(ListeningPair(mode: mode, profile: personalProfile, mix: params,
                                               coast: coast, speaker: speakerVoicing))
    }

    package func audition(_ index: Int) {
        guard canCompare, comparison.pair?.mode == mode else { return }
        do {
            try configureAudioSession()
            comparison.play(index, volume: volume)
        } catch { lastError = error.localizedDescription }
    }

    package func chooseComparison(_ index: Int) {
        guard canCompare, let pair = comparison.pair, pair.mode == mode,
              comparison.played.count == 2, pair.variants.indices.contains(index) else { return }
        var updated = personalProfile
        updated.choose(pair.variants[index], for: mode)
        commitPreference(updated)
    }

    package func undoComparison() {
        guard personalProfile.canUndoComparison(for: mode) else { return }
        var updated = personalProfile
        updated.undoComparison(for: mode)
        commitPreference(updated)
    }

    private func commitPreference(_ updated: PersonalSoundscapeProfile) {
        do {
            guard profileIsLoaded else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: profileStore.fileURL]) }
            try profileStore.save(updated)
            personalProfile = updated
            comparison.close()
            params = updated.tunedParams(for: mode, health: healthSummary)
        } catch { lastError = error.localizedDescription }
    }

    public var canShareMode: Bool {
        ordinaryPlayback && mode.anchor != .sleep
    }

    public func receiveSharedMode(_ shared: SoundscapeMode) {
        guard canReceivePlayback, shared.anchor != .sleep else { return }
        mode = shared
    }

    private var ordinaryPlayback: Bool {
        visualsActive && !wakeChimeActive && headphoneAlarmTargetDate == nil && alarmLevel == 0 &&
            !flowCycle.isEnabled && !session.dawnEnabled && levelMultiplier == 1
    }

    package var canTransfer: Bool { ordinaryPlayback && mode.supportsHold }

    func surrenderPlayback(now: Date = Date()) -> SessionTransfer? {
        guard isPlaying, canTransfer else { return nil }
        pause()
        guard !session.isFinished else { return nil }
        return SessionTransfer(id: UUID(), capturedAt: now, mode: mode, params: params, layers: layerMix,
                               coast: coast, cursor: musicPosition, heldChord: heldChord,
                               session: session, arrival: arrival, volume: volume, own: own, ownID: ownID)
    }

    var canReceivePlayback: Bool {
        canShareMode && !isPlaying && comparison.pair == nil && (session.durationSeconds == nil || session.isFinished)
    }

    @discardableResult
    func receivePlayback(_ transfer: SessionTransfer, now: Date = Date()) -> Bool {
        let key = "soundscape.receivedSessions"
        var recent = defaults.dictionary(forKey: key) as? [String: Date] ?? [:]
        recent = recent.filter { now.timeIntervalSince($0.value) <= SessionTransfer.lifetime }
        guard canReceivePlayback, recent[transfer.id.uuidString] == nil,
              let resumed = transfer.resumedSession(at: now) else { return false }
        recent[transfer.id.uuidString] = transfer.capturedAt
        defaults.set(recent, forKey: key)
        var incoming = transfer.layers
        incoming.binauralEnabled = incoming.binauralEnabled && layerMix.binauralEnabled
        incoming.amEnabled = incoming.amEnabled && layerMix.amEnabled
        mode = transfer.mode
        params = transfer.params
        volume = min(volume, transfer.volume)
        layerMix = incoming
        heldChord = transfer.heldChord
        coast = transfer.coast
        if let sound = transfer.own { playOwn(sound, id: transfer.ownID) }
        arrival = transfer.arrival
        session = resumed
        sessionStartedAt = now.addingTimeInterval(-resumed.elapsedSeconds)
        seekMusic(transfer.cursor)
        startPlayback(resuming: true)
        return isPlaying
    }

    // MARK: - Undo of a mode change

    /// The own mix that a mode change replaced.
    package struct DiscardedMix: Equatable {
        package let mode: SoundscapeMode
        package let params: SoundscapeParams
        package let layers: SoundscapeLayerMix
        package let heldChord: UInt16?
        var own: OwnSound?
        var ownID: UUID?

        package var title: String { own == nil ? "\(mode.title) mix" : "own sound" }
    }

    /// How long the undo stays on the screen.
    static let undoOffer: Duration = .seconds(12)

    /// Call before the mode change clears the mix. Untouched sounds need no undo.
    private func offerUndo(of previous: SoundscapeMode) {
        // Adaptive changes its own tone during the day, so only its layers count.
        let ownTone = previous != .adaptive && params != personalProfile.tunedParams(for: previous, health: healthSummary)
        undoTask?.cancel()
        // A saved own sound is one tap away, so only unsaved changes count.
        let discards = own == nil ? ownTone || layerMix.isCustomActive || layerMix.detail != nil || heldChord != nil
            : ownHasChanges
        guard discards else {
            discardedMix = nil
            return
        }
        discardedMix = DiscardedMix(mode: previous, params: params, layers: layerMix, heldChord: heldChord,
                                    own: own, ownID: ownID)
        undoTask = Task { [weak self] in
            try? await Task.sleep(for: Self.undoOffer)
            guard !Task.isCancelled else { return }
            self?.discardedMix = nil
        }
    }

    /// Brings back the mode with its mix. The volume, the timer and playback stay as they are.
    package func restoreDiscardedMix() {
        guard let mix = discardedMix else { return }
        mode = mix.mode
        params = mix.params
        layerMix = mix.layers
        heldChord = mix.heldChord
        if let sound = mix.own { playOwn(sound, id: mix.ownID) }
        undoTask?.cancel()
        discardedMix = nil
        syncKernel()
    }

    // MARK: - Custom Presets

    package func toggleHold() {
        if heldChord != nil {
            heldChord = nil
        } else {
            guard isPlaying, !wakeChimeActive, own == nil, mode.supportsHold, let kernel else { return }
            heldChord = kernel.soundingChord
        }
        syncKernel()
    }

    public func saveCurrentPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, loadPresets() else { return }
        var preset = SoundscapeCustomPreset(
            name: trimmed,
            mode: mode,
            bedsideRoom: bedsideRoom,
            params: params
        )
        preset.coast = coast
        if let heldChord {
            preset.moment = .init(chord: heldChord, layers: layerMix)
        } else {
            preset.detail = layerMix.detail
        }
        preset.own = own
        customPresets.insert(preset, at: 0)
        try? presetStore.save(customPresets)
        if own != nil { ownID = preset.id; savePlayerState() }
    }

    public func applyPreset(_ preset: SoundscapeCustomPreset) {
        mode = preset.mode
        bedsideRoom = preset.bedsideRoom
        coast = mode.supportsCoast ? preset.coast : nil
        heldChord = mode.supportsHold ? preset.moment?.chord : nil
        if heldChord != nil, var layers = preset.moment?.layers {
            // A saved texture must not switch on an optional headphone or pulse layer.
            layers.binauralEnabled = layers.binauralEnabled && layerMix.binauralEnabled
            layers.amEnabled = layers.amEnabled && layerMix.amEnabled
            layerMix = layers
        } else if layerMix.detail != preset.detail {
            layerMix.detail = preset.detail
        }
        params = preset.params
        if let sound = preset.own { playOwn(sound, id: preset.id) }
    }

    /// The parts of an own sound that is deleted while it plays stay, as an unsaved sound.
    public func deletePreset(_ preset: SoundscapeCustomPreset) {
        guard loadPresets() else { return }
        customPresets.removeAll { $0.id == preset.id }
        try? presetStore.save(customPresets)
        if ownID == preset.id { ownID = nil; savePlayerState() }
    }

    package func renamePreset(_ preset: SoundscapeCustomPreset, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        changePreset(preset.id) { $0.name = trimmed }
    }

    package func duplicatePreset(_ preset: SoundscapeCustomPreset) {
        guard loadPresets(), let index = customPresets.firstIndex(where: { $0.id == preset.id }) else { return }
        var copy = SoundscapeCustomPreset(name: "\(preset.name) copy", mode: preset.mode,
                                          bedsideRoom: preset.bedsideRoom, params: preset.params)
        copy.coast = preset.coast
        copy.detail = preset.detail
        copy.moment = preset.moment
        copy.own = preset.own
        customPresets.insert(copy, at: index + 1)
        try? presetStore.save(customPresets)
    }

    private func changePreset(_ id: UUID, _ change: (inout SoundscapeCustomPreset) -> Void) {
        guard loadPresets(), let index = customPresets.firstIndex(where: { $0.id == id }) else { return }
        change(&customPresets[index])
        try? presetStore.save(customPresets)
    }

    // MARK: - Own sounds

    package var ownSounds: [SoundscapeCustomPreset] { customPresets.filter { $0.own != nil } }

    private var ownPreset: SoundscapeCustomPreset? { customPresets.first { $0.id == ownID && $0.own != nil } }

    /// True for a new sound and for a saved one that differs from its saved form.
    package var ownHasChanges: Bool { own != nil && own != ownPreset?.own }

    /// The name of what plays: the own sound or the mode.
    public var soundTitle: String { own == nil ? mode.title : ownPreset?.name ?? "New sound" }

    public var soundSubtitle: String {
        own != nil ? "Own sound" : mode == .adaptive ? circadianPhaseName : mode.subtitle
    }

    public var isOwnSound: Bool { own != nil }

    /// Starts a new sound from a tone and a pad. It keeps the colour of the current mode.
    package func startOwnSound() {
        let base = mode == .adaptive || mode.anchor == .sleep ? SoundscapeMode.relax : mode
        // A second new sound starts from the beginning too, so leave the current one first.
        if own != nil || mode != base { mode = base }
        playOwn(OwnSound(), id: nil)
    }

    /// Writes the changes of a saved own sound over its saved form.
    package func saveOwnChanges() {
        guard let own, let ownID else { return }
        changePreset(ownID) {
            $0.own = own
            $0.params = params
        }
    }

    /// The mode is set already. Nothing of it may stay switched on behind the own sound.
    private func playOwn(_ sound: OwnSound, id: UUID?) {
        heldChord = nil
        if coast != nil { coast = nil }
        ownID = id
        own = sound.bounded
        seekMusic(.init())
        syncKernel()
        updateNowPlaying()
        savePlayerState()
    }

    // MARK: - Headphone Alarm Bridge

    public func scheduleHeadphoneAlarm(minutes: Int) {
        comparison.close()
        wakeGuardBlockedReason = nil
        headphoneAlarmTargetDate = Date().addingTimeInterval(TimeInterval(max(1, minutes) * 60))
        updateTickLoop()
        syncKernel()
    }

    public func cancelHeadphoneAlarm() {
        headphoneAlarmTargetDate = nil
        stopWakeChime()
        wakeGuardBlockedReason = nil
        updateTickLoop()
        syncKernel()
    }

    public func stopWakeChime() {
        wakeTask?.cancel()
        wakeTask = nil
        wakeChimeActive = false
        alarmLevel = 0
        updateTickLoop()
        syncKernel()
        if !isPlaying {
            scheduleIdleEnginePause()
        }
    }

    /// Starts the alarm chime on any output, the speaker included, until `stopWakeChime()`.
    public func startAlarm() {
        wakeGuardBlockedReason = nil
        guard startAudioEngine() else { return }
        wakeTask?.cancel()
        wakeTask = nil
        wakeChimeActive = true
        syncKernel()
        updateTickLoop()
    }

    /// Fires the wake chime *strictly* if headphones/Bluetooth audio are connected.
    @discardableResult
    public func triggerHeadphoneOnlyWakeUp(overrideRouteStatus: AudioRouteStatus? = nil) -> Bool {
        refreshAudioRoute()
        let activeRoute = overrideRouteStatus ?? routeStatus
        headphoneAlarmTargetDate = nil

        guard activeRoute.isHeadphones else {
            wakeChimeActive = false
            wakeGuardBlockedReason = "Blocked wake chime: output is \(activeRoute.outputName) (no headphones connected)."
            syncKernel()
            return false
        }

        wakeGuardBlockedReason = nil
        guard startAudioEngine() else { return false }
        wakeChimeActive = true
        syncKernel()
        updateTickLoop()

        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled else { return }
            self.stopWakeChime()
        }
        return true
    }

    public func togglePinnedMode(_ candidate: SoundscapeMode) {
        guard candidate != .bedside else { return }
        if let idx = pinnedModes.firstIndex(of: candidate) {
            if pinnedModes.count > 2 {
                pinnedModes.remove(at: idx)
            }
        } else {
            pinnedModes.append(candidate)
        }
    }

    public func isPinnedMode(_ candidate: SoundscapeMode) -> Bool {
        pinnedModes.contains(candidate)
    }

    // MARK: - Audio Graph

    private static let playerStateKey = "soundscape.player.state"
    private static let pinnedModesKey = "soundscape.player.pinnedModes"

    private struct PersistedPlayerState: Codable {
        var mode: SoundscapeMode
        var bedsideRoom: BedsideRoom
        var volume: Double
        var params: SoundscapeParams
        var layerMix: SoundscapeLayerMix
        var lastBranchByAnchor: [String: String]?
        var spatialAudioEnabled: Bool?
        var spatialRoomPreset: SpatialRoomPreset?
        var meditation: MeditationSettings?
        var coast: CoastalMix?
        var looks: [String: MotionLook]?
        var own: OwnSound?
        var ownID: UUID?
    }

    // MARK: - Sync

    /// Replaces the saved mixes with the merged set from another device (`SjelSync`).
    public func replaceCustomPresets(_ presets: [SoundscapeCustomPreset]) {
        guard loadPresets() else { return }
        customPresets = presets
        try? presetStore.save(presets)
    }

    /// Replaces the listening profile with the newer copy from another device (`SjelSync`).
    public func replacePersonalProfile(_ profile: PersonalSoundscapeProfile) {
        changeProfile { $0 = profile }
    }

    // MARK: - Saved files

    /// Reads the saved mixes once they can be read. False while the file exists but cannot be read.
    @discardableResult
    func loadPresets() -> Bool {
        guard !presetsAreLoaded else { return true }
        do {
            customPresets = try presetStore.load()
            presetsAreLoaded = true
            presetsProblem = nil
        } catch {
            Self.filesLog.error("Unreadable mixes, the file is kept: \(error.localizedDescription)")
            presetsProblem = "Your saved mixes cannot be read, so no mix can be saved. The file is kept: \(presetStore.fileURL.lastPathComponent)"
        }
        return presetsAreLoaded
    }

    /// The same for the listening profile.
    @discardableResult
    func loadProfile() -> Bool {
        guard !profileIsLoaded else { return true }
        do {
            personalProfile = try profileStore.load()
            profileIsLoaded = true
        } catch {
            Self.filesLog.error("Unreadable listening profile, the file is kept: \(error.localizedDescription)")
        }
        return profileIsLoaded
    }

    private func changeProfile(_ change: (inout PersonalSoundscapeProfile) -> Void) {
        let canSave = loadProfile()
        change(&personalProfile)
        if canSave { try? profileStore.save(personalProfile) }
    }

    private func restorePlayerState() {
        if let rawModes = defaults.stringArray(forKey: Self.pinnedModesKey) {
            let decoded = rawModes.compactMap(SoundscapeMode.init(rawValue:)).filter { $0 != .bedside }
            if !decoded.isEmpty {
                isRestoringState = true
                pinnedModes = decoded
                isRestoringState = false
            }
        }
        guard let data = defaults.data(forKey: Self.playerStateKey),
              let state = try? JSONDecoder().decode(PersistedPlayerState.self, from: data) else { return }
        isRestoringState = true
        defer { isRestoringState = false }
        if let savedBranches = state.lastBranchByAnchor {
            var restored: [SoundscapeAnchor: SoundscapeMode] = [:]
            for (anchorRaw, modeRaw) in savedBranches {
                if let anchor = SoundscapeAnchor(rawValue: anchorRaw),
                   let savedMode = SoundscapeMode(rawValue: modeRaw),
                   savedMode != .bedside {
                    restored[anchor] = savedMode
                }
            }
            lastBranchByAnchor = restored
        }
        mode = state.mode
        bedsideRoom = state.bedsideRoom
        volume = state.volume
        params = state.params
        layerMix = state.layerMix
        coast = mode.supportsCoast ? state.coast : nil
        for (raw, look) in state.looks ?? [:] {
            if let sound = SoundscapeMode(rawValue: raw) { looks[sound] = look }
        }
        if mode.anchor != .sleep {
            ownID = state.ownID
            own = state.own
        }
        if let savedPreset = state.spatialRoomPreset {
            spatialRoomPreset = savedPreset
        } else {
            spatialRoomPreset = (state.spatialAudioEnabled ?? false) ? .warmStudio : .off
        }
        if let savedMeditation = state.meditation {
            meditation = savedMeditation
        }
    }

    private func savePinnedModes() {
        guard !isRestoringState else { return }
        defaults.set(pinnedModes.map(\.rawValue), forKey: Self.pinnedModesKey)
    }

    private func savePlayerState() {
        guard !isRestoringState else { return }
        let serializedBranches = Dictionary(
            uniqueKeysWithValues: lastBranchByAnchor.map { ($0.key.rawValue, $0.value.rawValue) }
        )
        let state = PersistedPlayerState(
            mode: mode,
            bedsideRoom: bedsideRoom,
            volume: volume,
            params: params,
            layerMix: layerMix,
            lastBranchByAnchor: serializedBranches,
            spatialAudioEnabled: spatialAudioEnabled,
            spatialRoomPreset: spatialRoomPreset,
            meditation: meditation,
            coast: coast,
            looks: looks.isEmpty ? nil : Dictionary(uniqueKeysWithValues: looks.map { ($0.key.rawValue, $0.value) }),
            own: own,
            ownID: ownID
        )
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Self.playerStateKey)
        }
    }

    @discardableResult
    private func startAudioEngine() -> Bool {
        comparison.close()
        do {
            try configureAudioSession()
            let engine = try self.engine ?? makeAudioGraph()
            // Tests run the real graph but must not play through the speakers.
            if isRunningTests { engine.mainMixerNode.outputVolume = 0 }
            if !engine.isRunning {
                try engine.start()
            }
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    private func makeAudioGraph() throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        let outputFormat = engine.outputNode.outputFormat(forBus: 0)
        guard outputFormat.sampleRate > 0, outputFormat.channelCount > 0,
              let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: outputFormat.sampleRate, channels: 2) else {
            throw AudioOutputError.unavailable
        }

        let kernel = SoundscapeKernel(sampleRate: Float(outputFormat.sampleRate))
        let node = Self.makeSourceNode(format: stereoFormat, kernel: kernel)
        let reverb = AVAudioUnitReverb()
        reverb.bypass = true
        reverb.wetDryMix = 0
        loadedReverbPreset = nil
        engine.attach(node)
        engine.attach(reverb)
        try engine.connectNode(node, to: reverb, format: stereoFormat)
        try engine.connectNode(reverb, to: engine.mainMixerNode, format: stereoFormat)
        self.engine = engine
        self.spatialReverb = reverb
        self.kernel = kernel
        syncKernel()
        syncSpatialNode()
        return engine
    }

    private func syncSpatialNode() {
        let decision = spatialAcousticDecision
        spatialController.apply(decision)
        guard let reverb = spatialReverb else { return }
        if decision.isSpatialActive {
            let targetPreset = decision.effectivePreset.avReverbPreset
            if loadedReverbPreset != targetPreset {
                reverb.loadFactoryPreset(targetPreset)
                loadedReverbPreset = targetPreset
            }
        }
        reverb.bypass = !decision.isSpatialActive
        reverb.wetDryMix = decision.reverbWetDryMix
    }

    private enum AudioOutputError: LocalizedError {
        case unavailable

        var errorDescription: String? { "No audio output is available." }
    }

    nonisolated private static func makeSourceNode(
        format: AVAudioFormat,
        kernel: SoundscapeKernel
    ) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let ablPointer = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard ablPointer.count >= 2,
                  let left = ablPointer[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = ablPointer[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            kernel.render(left: left, right: right, frameCount: Int(frameCount))
            return noErr
        }
    }

    public func updateHealthSummary(_ summary: HealthSleepSummary) {
        healthSummary = summary
        if mode == .adaptive {
            params = CircadianProfile.current(health: summary).params
        }
        syncKernel()
    }

    private func syncKernel() {
        let profile = CircadianProfile.current(health: healthSummary)
        let effective = mode == .adaptive ? profile.underlyingMode : mode
        let travel = mode == .transit ? TransitEnvelope.gain(arrival: arrival, now: Date()) : 1
        var state = KernelControlState(
            mode: mode,
            effectiveMode: effective,
            bedsideRoom: bedsideRoom,
            params: params,
            volume: Float(volume),
            isPlaying: isPlaying,
            arcEnvelope: Float(session.arcEnvelope(for: effective) * min(max(levelMultiplier, 0), 1) * travel),
            wakeChimeActive: wakeChimeActive,
            speakerVoicing: speakerVoicing,
            alarmLevel: Float(alarmLevel),
            layerMix: layerMix,
            biometricPulseScale: Float(biometricContext.pulseScale),
            isStereoHeadphones: routeStatus.isStereoHeadphones,
            meditationBellTrigger: bellTriggerCount,
            meditationBellPitch: bellPitchHz,
            analysisEnabled: visualsWanted
        )
        state.heldChord = heldChord
        state.start = startPosition
        state.revision = musicRevision
        state.coast = coast
        state.own = own
        state.progress = session.durationSeconds == nil ? nil : session.progress
        kernel?.updateControl(state)
        let sessionEndDate: Date? = (isPlaying && session.remainingSeconds != nil)
            ? Date().addingTimeInterval(session.remainingSeconds ?? 0)
            : nil
        let shared = SoundscapeSharedSnapshot(
            mode: mode,
            isPlaying: isPlaying,
            circadianPhase: profile.phaseName,
            healthSummary: healthSummary,
            sessionEndDate: sessionEndDate,
            headphoneAlarmTargetDate: headphoneAlarmTargetDate,
            pinnedModes: pinnedModes,
            ownTitle: own == nil ? nil : soundTitle
        )
        let endDelta = abs((shared.sessionEndDate?.timeIntervalSince1970 ?? 0) - (lastShared?.sessionEndDate?.timeIntervalSince1970 ?? 0))
        // syncKernel runs on every clock tick; write the shared file only when meaningful state changes.
        if shared.mode != lastShared?.mode || shared.ownTitle != lastShared?.ownTitle || shared.isPlaying != lastShared?.isPlaying
            || shared.circadianPhase != lastShared?.circadianPhase || shared.healthSummary != lastShared?.healthSummary
            || shared.headphoneAlarmTargetDate != lastShared?.headphoneAlarmTargetDate
            || shared.pinnedModes != lastShared?.pinnedModes
            || (shared.sessionEndDate == nil) != (lastShared?.sessionEndDate == nil)
            || endDelta > 2.0 {
            try? sharedStore.save(shared)
            lastShared = shared
        }
    }

    private var speakerVoicing: Bool {
        #if os(iOS)
        !routeStatus.isHeadphones
        #else
        false
        #endif
    }

    private func updateTickLoop(restart: Bool = false) {
        guard needsTickLoop else {
            tickTask?.cancel()
            tickTask = nil
            return
        }
        if restart, tickTask != nil {
            advanceSessionClock()
            tickTask?.cancel()
            tickTask = nil
        }
        if isPlaying, lastTickDate == nil || tickTask == nil {
            lastTickDate = Date()
        }
        startTickLoop()
    }

    private func startTickLoop() {
        guard tickTask == nil, needsTickLoop else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.needsTickLoop else {
                    self?.tickTask = nil
                    break
                }
                try? await Task.sleep(for: .milliseconds(self.visualsWanted ? 66 : 1000))
                guard !Task.isCancelled else { break }
                self.advanceSessionClock()
                if self.visualsWanted, let snap = self.kernel?.visualSnapshot() {
                    let alpha: Float = 0.24
                    let prev = self.visualSnapshot
                    let smoothedRms = prev.rms * (1 - alpha) + snap.rms * alpha
                    let smoothedBands = prev.bandLevels.smoothed(towards: snap.bandLevels, alpha: alpha)
                    self.visualSnapshot = AudioVisualSnapshot(bandLevels: smoothedBands, rms: smoothedRms)
                }
                if self.session.isFinished && self.isPlaying {
                    let completedDuration = self.session.durationSeconds ?? 0
                    let startedAt = self.sessionStartedAt ?? Date().addingTimeInterval(-completedDuration)
                    if completedDuration > 0 {
                        self.onSessionCompleted?(self.mode, completedDuration, startedAt)
                    }
                    if self.mode == .meditate && self.meditation.enabled {
                        self.ringMeditationBell(pitch: 540.0)
                    }
                    if self.flowCycle.isEnabled {
                        if self.flowCycle.isBreak {
                            self.flowCycle.isBreak = false
                            self.mode = .focus
                            if let work = self.flowSound {
                                self.mode = work.mode
                                self.playOwn(work.sound, id: work.id)
                            }
                            self.startTimedSession(minutes: self.flowCycle.focusMinutes)
                        } else {
                            self.flowCycle.completedFocusBlocks += 1
                            self.flowCycle.isBreak = true
                            self.flowSound = self.own.map { ($0, self.ownID, self.mode) }
                            self.mode = .relax
                            self.startTimedSession(minutes: self.flowCycle.breakMinutes)
                        }
                    } else {
                        self.pause()
                    }
                }
                if let target = self.headphoneAlarmTargetDate, Date() >= target {
                    _ = self.triggerHeadphoneOnlyWakeUp()
                }
                if !self.needsTickLoop {
                    self.tickTask = nil
                    break
                }
            }
        }
    }

    private func advanceSessionClock(publish: Bool = false) {
        guard isPlaying, let last = lastTickDate else { return }
        let now = Date()
        let delta = max(0, now.timeIntervalSince(last))
        lastTickDate = now
        if session.durationSeconds != nil { unpublishedSeconds += delta }
        if session.durationSeconds != nil, publish || session.showsChange(after: unpublishedSeconds) {
            session.elapsedSeconds += unpublishedSeconds
            unpublishedSeconds = 0
            if mode == .meditate && meditation.enabled && meditation.intervalBellMinutes > 0 {
                let intervalSecs = Double(meditation.intervalBellMinutes * 60)
                let idx = Int(session.elapsedSeconds / intervalSecs)
                if idx > lastIntervalBellIndex && (session.remainingSeconds ?? 0) > 10 {
                    lastIntervalBellIndex = idx
                    ringMeditationBell(pitch: 324.0)
                }
            }
        }
        if (session.durationSeconds != nil || arrival != nil), now.timeIntervalSince(lastSessionKernelSync) >= 1.0 {
            lastSessionKernelSync = now
            syncKernel()
        }
        if (mode == .meditate || mode == .relax || mode == .nightSky) && meditation.enabled {
            breathElapsed += delta
            let frame = meditation.pattern.evaluate(at: breathElapsed)
            breathState = frame
            if frame.phase != lastBreathPhase {
                let isTransition = lastBreathPhase != nil
                lastBreathPhase = frame.phase
                if isTransition && meditation.phaseCuesEnabled {
                    ringMeditationBell(pitch: frame.phase.bellPitchHz)
                }
                if meditation.hapticsEnabled {
                    let duration = meditation.pattern.duration(for: frame.phase)
                    breathHaptics.playPhase(frame.phase, duration: duration, pattern: meditation.pattern)
                }
            }
        } else if breathState != nil {
            breathState = nil
            lastBreathPhase = nil
            breathHaptics.stop()
        }
    }

    private func configureAudioSession() throws {
        #if os(iOS)
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playback, mode: .default, options: [])
        // Larger CoreAudio buffer (~2048 frames at 48 kHz) cuts overnight audio-thread wakeups.
        try? audioSession.setPreferredIOBufferDuration(0.046)
        try audioSession.setActive(true)
        refreshAudioRoute()
        #endif
    }

    nonisolated static func classifyIOSRoute(
        outputName: String?,
        hasHeadphonePort: Bool,
        isMonoHeadphonePort: Bool,
        portChannelCount: Int?,
        sessionChannelCount: Int,
        isMonoAudio: Bool = false
    ) -> AudioRouteStatus {
        let name = (outputName?.isEmpty == false ? outputName! : "Unknown Output")
        guard hasHeadphonePort else {
            let channels = max(0, sessionChannelCount > 0 ? sessionChannelCount : (portChannelCount ?? 0))
            return AudioRouteStatus(outputName: name, isHeadphones: false, channelCount: channels)
        }
        let channels: Int
        if isMonoAudio || isMonoHeadphonePort {
            channels = sessionChannelCount > 0 ? 1 : 0
        } else if sessionChannelCount < 2 {
            channels = max(0, sessionChannelCount)
        } else if let portChannels = portChannelCount, portChannels > 0 {
            channels = min(portChannels, sessionChannelCount)
        } else {
            channels = sessionChannelCount
        }
        return AudioRouteStatus(outputName: name, isHeadphones: true, channelCount: channels)
    }

    func applyRouteStatus(_ next: AudioRouteStatus) {
        if next != routeStatus {
            comparison.close()
            routeStatus = next
            syncKernel()
            syncSpatialNode()
        }
    }

    private func refreshAudioRoute() {
        #if os(iOS)
        let audioSession = AVAudioSession.sharedInstance()
        let outputs = audioSession.currentRoute.outputs
        let hasSpeakerOutput = outputs.contains { out in
            out.portType == .builtInSpeaker || out.portType == .builtInReceiver
        }
        let headphonePort = hasSpeakerOutput ? nil : outputs.first { out in
            out.portType == .headphones ||
            out.portType == .bluetoothA2DP ||
            out.portType == .bluetoothHFP ||
            out.portType == .bluetoothLE ||
            out.portType == .usbAudio
        }
        let portChannels = headphonePort?.channels?.count ?? outputs.first?.channels?.count
        let name = headphonePort?.portName ?? outputs.first?.portName ?? "Unknown Output"
        let next = Self.classifyIOSRoute(
            outputName: name,
            hasHeadphonePort: headphonePort != nil,
            isMonoHeadphonePort: headphonePort?.portType == .bluetoothHFP,
            portChannelCount: portChannels,
            sessionChannelCount: audioSession.outputNumberOfChannels,
            isMonoAudio: UIAccessibility.isMonoAudioEnabled
        )
        applyRouteStatus(next)
        #else
        applyRouteStatus(MacAudioRoute.currentStatus())
        #endif
    }

    private func observeRouteChanges() {
        #if os(iOS)
        observerBag.add(
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshAudioRoute()
                }
            }
        )
        observerBag.add(
            NotificationCenter.default.addObserver(
                forName: UIAccessibility.monoAudioStatusDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshAudioRoute()
                }
            }
        )
        #else
        macRouteObserver = MacAudioRouteObserver { [weak self] in
            Task { @MainActor in
                self?.refreshAudioRoute()
            }
        }
        #endif
    }

    /// A call, Siri or another app's audio stops the engine. During a night the sound must come
    /// back by itself, or the app is suspended and the alarm never plays.
    private func observeInterruptions() {
        #if os(iOS)
        // UIKit posts these on the main thread.
        observerBag.add(
            NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.isInBackground = true }
            }
        )
        observerBag.add(
            NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.isInBackground = false }
            }
        )
        observerBag.add(
            NotificationCenter.default.addObserver(
                forName: AVAudioSession.resumptionRecommendationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                let context = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
                guard context?.recommendation == .shouldResume else { return }
                Task { @MainActor in self?.resumeAfterInterruption() }
            }
        )
        #elseif os(macOS)
        observerBag.add(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didHideNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.isInBackground = true }
            }
        )
        observerBag.add(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didUnhideNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.isInBackground = false }
            }
        )
        #endif
        observerBag.add(
            NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: nil,
                queue: nil
            ) { [weak self] note in
                guard let changedEngine = note.object as? AVAudioEngine else { return }
                let id = ObjectIdentifier(changedEngine)
                Task { @MainActor in self?.rebuildAudioGraph(for: id) }
            }
        )
    }

    private func rebuildAudioGraph(for id: ObjectIdentifier) {
        guard let engine, ObjectIdentifier(engine) == id else { return }
        // A restart alone can retain the old render format and frame limits, e.g. when
        // switching from 96 kHz Mac speakers to 48 kHz AirPods. Build against the new output.
        engine.stop()
        if let kernel { seekMusic(kernel.position) }
        self.engine = nil
        spatialReverb = nil
        kernel = nil
        resumeAfterInterruption()
    }

    private func resumeAfterInterruption() {
        guard isPlaying || wakeChimeActive else { return }
        startAudioEngine()
        syncKernel()
        syncSpatialNode()
    }

    private func cycleMode(step: Int) {
        let list = pinnedModes.isEmpty ? SoundscapeMode.allCases.filter { $0 != .bedside } : pinnedModes
        guard !list.isEmpty else { return }
        if let idx = list.firstIndex(of: mode) {
            let next = (idx + step + list.count) % list.count
            mode = list[next]
        } else {
            mode = list[0]
        }
    }

    private var isRunningTests: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.processName.contains("testing")
    }

    private func setupRemoteCommands() {
        guard !isRunningTests else { return }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.cycleMode(step: 1) }
            return .success
        }
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.cycleMode(step: -1) }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard !isRunningTests else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: "Soundscape · \(soundTitle)",
            MPMediaItemPropertyArtist: mode == .adaptive ? "Sjel · \(circadianPhaseName)" : "Sjel · \(mode.anchor.title)",
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: session.durationSeconds == nil,
            MPMediaItemPropertyArtwork: nowPlayingArtwork(for: mode)
        ]
        if let duration = session.durationSeconds {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = session.elapsedSeconds
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func nowPlayingArtwork(for targetMode: SoundscapeMode) -> MPMediaItemArtwork {
        if let cached = artworkCache[targetMode] {
            return cached
        }
        let artwork = Self.makeArtwork(for: targetMode)
        artworkCache[targetMode] = artwork
        return artwork
    }

    nonisolated private static func makeArtwork(for targetMode: SoundscapeMode) -> MPMediaItemArtwork {
        let size = CGSize(width: 300, height: 300)
        #if os(iOS)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            UIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1).setFill()
            ctx.fill(rect)

            let accent = UIColor(targetMode.accentColor)
            let secondary = UIColor(targetMode.secondaryColor)
            let colors = [accent.withAlphaComponent(0.65).cgColor, secondary.withAlphaComponent(0.35).cgColor, UIColor.clear.cgColor] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.45, 1]) {
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                ctx.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 8, endCenter: center, endRadius: 145, options: [])
            }

            let config = UIImage.SymbolConfiguration(pointSize: 88, weight: .light)
            if let symbol = UIImage(systemName: targetMode.systemImage, withConfiguration: config)?.withTintColor(.white.withAlphaComponent(0.92), renderingMode: .alwaysOriginal) {
                let symSize = symbol.size
                symbol.draw(at: CGPoint(x: (size.width - symSize.width) / 2, y: (size.height - symSize.height) / 2))
            }
        }
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
        #elseif os(macOS)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1).setFill()
            rect.fill()
            let accent = NSColor(targetMode.accentColor).withAlphaComponent(0.55)
            let secondary = NSColor(targetMode.secondaryColor).withAlphaComponent(0.25)
            if let gradient = NSGradient(colors: [accent, secondary, .clear]) {
                gradient.draw(in: rect, relativeCenterPosition: .zero)
            }
            if let symbol = NSImage(systemSymbolName: targetMode.systemImage, accessibilityDescription: targetMode.title) {
                let config = NSImage.SymbolConfiguration(pointSize: 88, weight: .light)
                let tinted = symbol.withSymbolConfiguration(config) ?? symbol
                let symSize = tinted.size
                let dest = NSRect(x: (rect.width - symSize.width) / 2, y: (rect.height - symSize.height) / 2, width: symSize.width, height: symSize.height)
                tinted.draw(in: dest, from: .zero, operation: .sourceOver, fraction: 0.92)
            }
            return true
        }
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
        #endif
    }
}
