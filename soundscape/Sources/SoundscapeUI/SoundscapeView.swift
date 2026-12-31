import SoundscapeKit
import SjelKit
import SwiftUI

/// The two pages of the Soundscape screen. The page is what you look at, not what plays.
public enum SoundscapePage: Hashable, Sendable {
    case listen, sleep

    /// The page that fits the sound, used while nothing else was chosen.
    init(following mode: SoundscapeMode) { self = mode.anchor == .sleep ? .sleep : .listen }
}

/// One screen for listening and sleeping, on the Mac and the iPhone.
/// Browse in the library without interrupting playback. Show one adjustment panel at a time.
public struct SoundscapeView: View {
    @Bindable var player: SoundscapePlayer
    @Bindable var night: SleepCycleController
    /// Nil follows the sound.
    @Binding private var page: SoundscapePage?
    private let scrollsWhenNeeded: Bool
    private let trailingHeaderInset: CGFloat
    private let arrivals: [SoundscapeArrival]
    private let handoffType: String?
    #if os(macOS)
    @State private var playbackLink = PlaybackLink()
    #endif
    private let onOpenHeadphoneAlarm: (() -> Void)?

    @Environment(SjelSync.self) private var sync: SjelSync?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme
    @State private var panel: SoundscapePanel?
    @State private var browsing = false
    @State private var nap = NapOptions()
    @State private var zenMode = false
    @State private var showZenHint = false
    @State private var zenHintTask: Task<Void, Never>?
    @State private var orbCenter: CGPoint?
    @State private var chromeIdle = false
    @State private var activity = ActivityClock()
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private var transitionAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.22)
    }

    /// Seconds without a tap or pointer movement before the controls fade out during playback.
    static let idleDelay: TimeInterval = 3.5

    /// The controls may fade out: music plays and nothing is open. VoiceOver keeps them.
    private var canAutoHide: Bool {
        player.isPlaying && !player.wakeChimeActive && panel == nil && !browsing && !isSleep
            && !zenMode && !voiceOver
    }

    private var chromeHidden: Bool { chromeIdle && canAutoHide }

    /// A tap or pointer movement brings the controls back and restarts the idle delay.
    private func noteActivity() {
        activity.last = .now
        if chromeIdle {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { chromeIdle = false }
        }
    }

    public init(
        player: SoundscapePlayer,
        night: SleepCycleController,
        page: Binding<SoundscapePage?>,
        scrollsWhenNeeded: Bool = true,
        onOpenHeadphoneAlarm: (() -> Void)? = nil,
        arrivalOptions: [SoundscapeArrival] = [],
        handoffType: String? = nil,
        trailingHeaderInset: CGFloat = 0
    ) {
        self.player = player
        self.night = night
        _page = page
        self.scrollsWhenNeeded = scrollsWhenNeeded
        self.onOpenHeadphoneAlarm = onOpenHeadphoneAlarm
        self.arrivals = arrivalOptions
        self.handoffType = handoffType
        self.trailingHeaderInset = trailingHeaderInset
    }

    private var accentText: Color { player.mode.accentColor.readable(in: colorScheme) }

    private var isSleep: Bool { (page ?? SoundscapePage(following: player.mode)) == .sleep }

    /// Keeps nil while the choice matches the sound, so that the page follows the next sound again.
    private var pageChoice: Binding<SoundscapePage> {
        Binding(get: { isSleep ? .sleep : .listen },
                set: { page = $0 == SoundscapePage(following: player.mode) ? nil : $0 })
    }

    /// Zen is the full-screen coastal scene. Other sounds rely on the idle auto-hide.
    private var zen: Bool {
        zenMode && player.coast != nil && !showsNight && !browsing && !player.wakeChimeActive
    }

    private var showsNight: Bool { night.phase != .idle }

    private var nightActive: Binding<Bool> {
        Binding(get: { showsNight }, set: { if !$0 && night.phase == .morning { night.dismissMorning() } })
    }

    public var body: some View {
        GeometryReader { geometry in
            let wide = SoundscapePanel.docks(in: geometry.size.width)
            HStack(spacing: 0) {
                playerSurface
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(StageClip(sides: wide))
                if wide, panel != nil {
                    settings(inset: trailingHeaderInset)
                        .frame(width: SoundscapePanel.width)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .sheet(isPresented: Binding(
                get: { !wide && panel != nil },
                set: { if !$0 && !wide { panel = nil } }
            )) {
                settings(inset: 0)
                    #if os(macOS)
                    .frame(width: SoundscapePanel.width, height: 480)
                    #else
                    // The scenes leave the artwork in sight, so each choice shows at once.
                    .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.fraction(panel == .scene ? 0.46 : 0.72), .large])
                    .presentationDragIndicator(.visible)
                    #endif
            }
        }
        .background { stage }
        #if os(macOS)
        .onDisappear { playbackLink.cancel() }
        .onChange(of: player.canTransfer && !showsNight) { _, allowed in
            if !allowed { playbackLink.cancel() }
        }
        #endif
        .onChange(of: showsNight) { _, active in
            if active {
                browsing = false
                panel = nil
            }
        }
        .onChange(of: player.mode) {
            #if os(macOS)
            playbackLink.cancel()
            #endif
            zenMode = false
            // A new own sound opens with its mixer, and its mode may change at the same moment.
            if !isSleep && !player.isOwnSound { panel = nil }
        }
        .onChange(of: isSleep) {
            zenMode = false
            if isSleep || !player.isOwnSound { panel = nil }
            if !isSleep { nap = NapOptions() }
        }
        .animation(transitionAnimation, value: browsing)
        .animation(transitionAnimation, value: panel)
        .animation(transitionAnimation, value: zenMode)
        .transaction { transaction in
            if reduceMotion { transaction.disablesAnimations = true; transaction.animation = nil }
        }
        // Tell the other devices at once instead of at the next sync interval.
        .onChange(of: player.isPlaying) { sync?.scheduleSync() }
        .onChange(of: showsNight) { sync?.scheduleSync() }
        .sensoryFeedback(.selection, trigger: player.mode)
        .sensoryFeedback(.impact(weight: .medium), trigger: player.isPlaying)
        #if os(iOS)
        .fullScreenCover(isPresented: nightActive) {
            NightView(player: player, night: night)
        }
        #else
        .allowsHitTesting(!showsNight)
        .accessibilityHidden(showsNight)
        .overlay {
            if showsNight {
                NightView(player: player, night: night)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: showsNight)
        #endif
    }

    @ViewBuilder
    private func settings(inset: CGFloat) -> some View {
        if let selection = $panel.whilePresent() {
            SoundscapeSettings(player: player, night: night, isSleep: isSleep, selection: selection, nap: $nap,
                               arrivals: arrivals, trailingInset: inset, close: { panel = nil }) {
                #if os(macOS)
                if let handoffType, !showsNight {
                    if playbackLink.offered {
                        Text("Open Sjel from Handoff on your iPhone. The Mac pauses when you confirm.")
                            .font(.subheadline)
                        Button("Cancel move") { playbackLink.cancel() }
                    } else if player.canTransfer && player.isPlaying {
                        Button("Move to iPhone", systemImage: "iphone") {
                            playbackLink.offer(type: handoffType, player: player) { [night] in
                                night.phase == .idle
                            }
                        }
                    }
                    if let message = playbackLink.message { Text(message).font(.subheadline) }
                }
                #endif
            }
        }
    }

    /// Adaptive ambient stage behind the player; bleeds under navigation and toolbars in both Light and Dark modes.
    @ViewBuilder
    private var stage: some View {
        if isSleep && !player.wakeChimeActive {
            // Cards need a quiet page behind them.
            Rectangle().fill(SjelSurface.canvas).ignoresSafeArea()
        } else {
            listenStage
        }
    }

    private var listenStage: some View {
        LinearGradient(
            colors: colorScheme == .dark
                ? [
                    Color(red: 0.03, green: 0.04, blue: 0.07),
                    player.mode.secondaryColor.opacity(0.36),
                    Color(red: 0.02, green: 0.03, blue: 0.05)
                ]
                : [
                    Color(red: 0.95, green: 0.97, blue: 0.99),
                    player.mode.accentColor.opacity(0.14),
                    Color(red: 0.92, green: 0.95, blue: 0.98)
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .background(colorScheme == .dark ? Color.black : Color(red: 0.95, green: 0.97, blue: 0.99))
        .ignoresSafeArea()
    }

    private var playerSurface: some View {
        ZStack {
            // The night has its own display. Do not animate an obscured player canvas.
            if zen {
                CoastalZen(player: player)
            } else if !showsNight && !browsing && (!isSleep || player.wakeChimeActive) {
                SoundscapeVisualizerBridge(player: player, focus: orbCenter, dimmed: !chromeHidden)
                    .allowsHitTesting(false)
            }

            if zen {
                Button { zenMode = false } label: {
                    Color.clear.contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if showZenHint {
                                Text("Tap anywhere to show controls")
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .padding(20)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Exit Zen")
                .keyboardShortcut(.cancelAction)
            } else if browsing && !showsNight {
                SoundLibrary(player: player, night: night, trailingInset: trailingHeaderInset) {
                    // The page follows the chosen sound.
                    page = nil
                    browsing = false
                } create: {
                    player.startOwnSound()
                    page = nil
                    browsing = false
                    panel = .sound
                } close: {
                    browsing = false
                }
                .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
            } else if scrollsWhenNeeded || isSleep {
                GeometryReader { geometry in
                    ScrollView(.vertical, showsIndicators: false) {
                        controls.frame(minHeight: geometry.size.height)
                    }
                    .defaultScrollAnchor(.top)
                }
            } else {
                controls
            }
        }
        .contentShape(Rectangle())
        #if os(macOS)
        .onContinuousHover { phase in
            // SwiftUI repeats the hover when content under a resting pointer redraws,
            // for example the timer readout. Only real movement counts as activity.
            guard case .active(let point) = phase else { activity.pointer = nil; return }
            if let last = activity.pointer, hypot(point.x - last.x, point.y - last.y) < 2 { return }
            activity.pointer = point
            noteActivity()
        }
        #endif
        // A pause, a panel or Sleep shows the controls; the next playback waits the full delay again.
        .onChange(of: canAutoHide) { _, allowed in
            if !allowed { chromeIdle = false }
        }
        .task(id: canAutoHide && !chromeIdle) {
            guard canAutoHide, !chromeIdle else { return }
            // Starting play, closing a panel or waking the controls counts as activity.
            activity.last = .now
            while !Task.isCancelled {
                let wait = activity.last.addingTimeInterval(Self.idleDelay).timeIntervalSinceNow
                if wait <= 0 {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.8)) { chromeIdle = true }
                    return
                }
                try? await Task.sleep(for: .seconds(wait))
            }
        }
        .onTapGesture { noteActivity() }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            topBar
                .autoHidden(chromeHidden)
            if isSleep { sleepHeader }
            ElsewhereLine(sync: sync).autoHidden(chromeHidden)

            // The Sleep page starts with its card. A ringing chime needs the stop button on both pages.
            if !isSleep || player.wakeChimeActive {
                Spacer(minLength: 6)
                orbCenterControls
                Spacer(minLength: 6)
                if !isSleep { soundButton.autoHidden(chromeHidden) }
                // The time stays readable, quieter, while the controls rest.
                SoundscapeStatusReadout(player: player)
                    .opacity(chromeHidden ? 0.55 : 1)
            }

            if let blocked = player.wakeGuardBlockedReason {
                Label(blocked, systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.orange.opacity(0.20), in: Capsule())
                    .foregroundStyle(.orange)
            }

            PlaybackProblem(player: player)
            if player.headphoneAlarmTargetDate != nil {
                HeadphoneAlarmStatus(player: player)
                    .autoHidden(chromeHidden)
            }
            if !isSleep, let mix = player.discardedMix {
                Button("Undo: back to my \(mix.title)", systemImage: "arrow.uturn.backward",
                       action: player.restoreDiscardedMix)
                    .font(.caption.weight(.medium))
                    .buttonStyle(.glass)
                    .accessibilityIdentifier("soundscape.undoMix")
            }

            if isSleep {
                SleepPlanPanel(player: player, night: night, nap: nap) {
                    panel = .plan
                }
                .frame(maxWidth: 520)
                Spacer(minLength: 0)
            } else {
                quickModeStrip
                    .autoHidden(chromeHidden)
                if player.heldChord != nil && panel != .tune && !player.wakeChimeActive {
                    Button("Release harmony", systemImage: "pin.slash", action: player.toggleHold)
                        .font(.caption.weight(.medium))
                        .buttonStyle(.glass)
                        .autoHidden(chromeHidden)
                }
                dock
                    .autoHidden(chromeHidden)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private var quickModeStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if player.isOwnSound {
                        SjelChip(player.soundTitle, systemImage: "slider.vertical.3", tint: player.mode.accentColor,
                                 isSelected: true) { panel = .sound }
                    }
                    // Sleep has its own page, one tap away at the top.
                    ForEach(player.quickModes.filter { $0 != .sleep }) { mode in
                        SjelChip(mode.title, systemImage: mode.systemImage, tint: mode.accentColor, isSelected: player.mode == mode && !player.isOwnSound) {
                            player.mode = mode
                        }
                    }
                    SjelChip("More…", tint: player.mode.accentColor, isSelected: false, action: openLibrary)
                        .accessibilityIdentifier("soundscape.library.more")
                }
                .padding(.horizontal, 4)
            }
        }
        .scrollClipDisabled()
        .frame(maxWidth: 520)
    }

    /// Volume and the settings of the sound, on one piece of glass.
    private var dock: some View {
        let large = typeSize.isAccessibilitySize
        let layout = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 0))
        return VStack(spacing: 4) {
            VolumeBar(volume: $player.volume, tint: player.mode.accentColor)
            layout {
                SoundscapeTimerDockButton(player: player, active: panel == .timer, accentTint: accentText) {
                    panel = panel == .timer ? nil : .timer
                }
                // Adaptive chooses its own sound, so only its tone can change.
                panelButton(player.mode == .adaptive ? .tune : .sound,
                            player.mode.anchor == .unwind && !player.isOwnSound ? "Breath & mix" : "Sound", "waveform")
                panelButton(.scene, "Scene", "swirl.circle.righthalf.filled")
                if let onOpenHeadphoneAlarm {
                    Button(action: onOpenHeadphoneAlarm) {
                        DockLabel(title: "Alarm", systemImage: "headphones", tint: alarmTint)
                    }
                    .accessibilityIdentifier("soundscape.settings.alarm")
                    .help("Headphones-only alarm: timer, nap or arrival")
                }
                if player.coast != nil {
                    Button(action: enterZen) { DockLabel(title: "Zen", systemImage: "eye.slash", tint: .primary) }
                        .accessibilityLabel("Zen mode")
                        .help("Hide controls for Zen view")
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 460)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.dockRadius, style: .continuous))
    }

    private static let dockRadius: CGFloat = 24

    private var alarmTint: Color { player.headphoneAlarmTargetDate != nil ? accentText : .primary }

    private func panelButton(_ target: SoundscapePanel, _ title: String, _ symbol: String, isOn: Bool = false) -> some View {
        let active = panel == target
        return Button {
            panel = active ? nil : target
        } label: {
            DockLabel(title: title, systemImage: symbol, tint: active || isOn ? accentText : .primary)
        }
        .accessibilityIdentifier("soundscape.settings.\(target.rawValue)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func enterZen() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.84)) {
            zenMode = true
            panel = nil
            showZenHint = true
        }
        zenHintTask?.cancel()
        zenHintTask = Task {
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.4)) { showZenHint = false }
        }
    }

    // MARK: - Header

    private func openLibrary() {
        zenMode = false
        panel = nil
        browsing = true
    }

    /// The page switch in the middle and the sound output at the edge, at the same place on both pages.
    private var topBar: some View {
        ZStack {
            Picker("Page", selection: pageChoice) {
                Text("Listen").tag(SoundscapePage.listen)
                Text("Sleep").tag(SoundscapePage.sleep)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 200)
            .accessibilityIdentifier("soundscape.page")
            // Status, not a control: no glass, so it does not look like a button.
            Image(systemName: player.routeStatus.isHeadphones ? "headphones" : "speaker.wave.2")
                .font(.callout.weight(.medium))
                .foregroundStyle(player.routeStatus.isHeadphones ? accentText : .secondary)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 28, height: 36)
                .help(player.routeStatus.outputName)
                .accessibilityLabel(player.routeStatus.outputName)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, trailingHeaderInset)
        }
    }

    /// The name of the sound under the orb. It opens the library.
    private var soundButton: some View {
        Button(action: openLibrary) {
            HStack(spacing: 7) {
                Text(player.soundTitle)
                    .font(.title2.bold())
                    .contentTransition(.interpolate)
                Image(systemName: "chevron.down")
                    .font(.footnote.bold())
                    .foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Browse sounds")
        .accessibilityHint("Open the sound library")
        .accessibilityIdentifier("soundscape.library.open")
    }

    private var sleepHeader: some View {
        HStack {
            Button(action: openLibrary) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Image(systemName: "moon.stars.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accentText)
                        Text("Sleep")
                            .font(.headline.weight(.semibold))
                        Image(systemName: "chevron.down")
                            .font(.caption2.bold())
                            .foregroundStyle(.secondary)
                    }
                    Text(night.selectedPlanKind.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .contentShape(RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
            .help("Browse sounds")
            .accessibilityHint("Open the sound library")
            .accessibilityIdentifier("soundscape.library.open")
            Spacer()
            Button {
                panel = panel == .tune ? nil : .tune
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.callout.weight(.medium))
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .glassEffect(panel == .tune ? .regular.tint(player.mode.accentColor.opacity(0.5)).interactive() : .regular.interactive(),
                         in: .circle)
            .accessibilityIdentifier("soundscape.settings.tune")
            .accessibilityLabel("Tune tone and saved mixes")
            .help("Tune tone and saved mixes")
        }
        .frame(maxWidth: 520)
    }

    // MARK: - Center Orb

    private var orbCenterControls: some View {
        Button {
            withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7)) {
                player.togglePlayPause()
            }
        } label: {
            Image(systemName: (player.isPlaying || player.wakeChimeActive) ? "pause.fill" : "play.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 80, height: 80)
                .glassEffect(.regular.tint(player.mode.accentColor.opacity(player.isPlaying ? 0.45 : 0.22)).interactive(),
                             in: .circle)
                .shadow(color: player.mode.accentColor.opacity(player.isPlaying ? 0.42 : 0.0), radius: 22)
                .scaleEffect(player.isPlaying ? 1.04 : 1.0)
                // The visualizer draws its rings around this point.
                .onGeometryChange(for: CGPoint.self) { proxy in
                    let frame = proxy.frame(in: .global)
                    return CGPoint(x: frame.midX, y: frame.midY)
                } action: { orbCenter = $0 }
        }
        .buttonStyle(.plain)
        .autoHidden(chromeHidden)
        .accessibilityLabel(player.isPlaying ? "Pause soundscape" : "Play soundscape")
        .accessibilityIdentifier("soundscape.playPause")
    }

    static func formatDurationString(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

/// Says why Play did nothing. The player clears the error at the next successful start.
public struct PlaybackProblem: View {
    let player: SoundscapePlayer

    public init(player: SoundscapePlayer) { self.player = player }

    public var body: some View {
        if let error = player.lastError, !player.isPlaying {
            Label("Sound problem: \(error)", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("soundscape.problem")
        }
    }
}

/// An armed headphone alarm, in every mode.
private struct HeadphoneAlarmStatus: View {
    let player: SoundscapePlayer

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { _ in
            if let remaining = player.headphoneAlarmRemainingSeconds {
                HStack(spacing: 10) {
                    Label("Wake in \(Int(ceil(remaining / 60))) min", systemImage: "headphones")
                    Button("Cancel", action: player.cancelHeadphoneAlarm)
                        .buttonStyle(.glass)
                        .accessibilityLabel("Cancel headphone alarm")
                }
                .font(.caption.weight(.medium))
            }
        }
    }
}

/// Isolates 1 Hz `session.remainingSeconds` reads for the timer dock button so `SoundscapeView.body` stays static.
private struct SoundscapeTimerDockButton: View {
    let player: SoundscapePlayer
    let active: Bool
    let accentTint: Color
    let action: () -> Void

    private var label: String {
        if player.flowCycle.isEnabled { return "Flow" }
        if let remaining = player.session.remainingSeconds {
            return "\(max(1, Int(ceil(remaining / 60)))) min"
        }
        return "Timer"
    }

    private var isOn: Bool {
        player.session.remainingSeconds != nil || player.flowCycle.isEnabled
    }

    var body: some View {
        Button(action: action) {
            DockLabel(title: label, systemImage: "timer", tint: active || isOn ? accentTint : .primary)
        }
        .background(active ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("soundscape.settings.timer")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Keeps the artwork out of the docked panel, and lets it run behind the title and the tab bar.
private struct StageClip: Shape {
    let sides: Bool

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: sides ? 0 : -200, dy: -200))
    }
}

/// Isolates 15 Hz `visualSnapshot` / `session` / `breathState` reads so `SoundscapeView.body` stays static during playback.
struct SoundscapeVisualizerBridge: View {
    let player: SoundscapePlayer
    let focus: CGPoint?
    let dimmed: Bool
    var isShown = true
    /// On the dark ground of the tiles, also in light mode.
    var vivid = false

    var body: some View {
        SoundscapeVisualizer(
            mode: player.mode,
            isPlaying: isShown && (player.isPlaying || player.wakeChimeActive),
            snapshot: player.visualSnapshot,
            phase: player.session.phase(for: player.mode),
            progress: player.session.durationSeconds != nil ? player.session.progress : nil,
            breathScale: player.breathState?.scale,
            focus: focus,
            look: player.look,
            dimmed: dimmed,
            vivid: vivid
        )
        .readsLevels(of: player, isShown: isShown)
    }
}

private struct SoundscapeStatusReadout: View {
    let player: SoundscapePlayer
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Digits roll; a change of state cross-fades instead of jumping.
        VStack(spacing: 10) { content }
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: stateKey)
    }

    private var stateKey: String {
        if player.wakeChimeActive { return "wake" }
        if let breath = player.breathState, player.isPlaying { return "breath-\(breath.phase.rawValue)" }
        if let remaining = player.session.remainingSeconds { return SoundscapeView.formatDurationString(remaining) }
        return player.isPlaying ? "continuous" : "ready"
    }

    @ViewBuilder
    private var content: some View {
        if let breath = player.breathState, player.isPlaying, !player.wakeChimeActive {
            Text(breath.phase.rawValue.capitalized)
                .font(.headline)
                .foregroundStyle(player.mode.accentColor.readable(in: colorScheme))
                .contentTransition(.opacity)
        }
        Text(line)
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .contentTransition(.numericText(countsDown: true))
    }

    private var line: String {
        if player.wakeChimeActive { return "Wake chime" }
        if player.isPlaying, player.breathState != nil { return player.meditation.pattern.subtitle }
        if let remaining = player.session.remainingSeconds {
            return "\(player.session.phase(for: player.mode).label) · \(SoundscapeView.formatDurationString(remaining)) left"
        }
        return player.layerMix.isCustomActive && !player.isOwnSound ? "Blended" : player.soundSubtitle
    }
}

/// One button of the glass panel: a symbol over its name, or beside it at large type.
private struct DockLabel: View {
    let title: String
    let systemImage: String
    let tint: Color
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 4))
        layout {
            Image(systemName: systemImage).font(.body.weight(.medium)).frame(height: 22)
            Text(title).font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: typeSize.isAccessibilitySize ? .leading : .center)
        .contentShape(Rectangle())
    }
}

#Preview("Soundscape Focus") {
    SoundscapeView(player: SoundscapePlayer(), night: SleepCycleController(), page: .constant(nil), scrollsWhenNeeded: true)
        .frame(width: 480, height: 680)
        .preferredColorScheme(.dark)
}

/// Holds the time of the last tap or pointer movement. Not observed, so a moving pointer
/// does not redraw the player.
private final class ActivityClock {
    var last = Date()
    /// The last pointer location that counted as activity, so a hover repeat in place is ignored.
    var pointer: CGPoint?
}

private extension View {
    /// Fades a control out while the player rests and keeps it from taking taps or focus.
    func autoHidden(_ hidden: Bool) -> some View {
        opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
    }
}

/// A slim volume track: drag or tap anywhere on it. The speaker shows the level.
struct VolumeBar: View {
    @Binding var volume: Double
    let tint: Color
    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let step = 0.05

    /// The volume for a touch at `x` on a track `width` points wide.
    static func level(at x: CGFloat, width: CGFloat) -> Double {
        Double(min(max(x / max(width, 1), 0), 1))
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: volume)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 26)
                .contentTransition(.symbolEffect(.replace))
            GeometryReader { geometry in
                let width = max(geometry.size.width, 1)
                ZStack(alignment: .leading) {
                    Rectangle().fill(.primary.opacity(0.14))
                    Rectangle()
                        .fill(tint.gradient)
                        .frame(width: width * min(max(volume, 0), 1))
                }
                .frame(height: dragging ? 10 : 6)
                .clipShape(Capsule())
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragging = true
                            volume = Self.level(at: value.location.x, width: width)
                        }
                        .onEnded { _ in dragging = false }
                )
            }
            .frame(height: 28)
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: dragging)
        }
        .padding(.horizontal, 8)
        .sensoryFeedback(.selection, trigger: volume <= 0.001 || volume >= 0.999)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Soundscape volume")
        .accessibilityValue("\(Int((volume * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: volume = min(1, volume + Self.step)
            case .decrement: volume = max(0, volume - Self.step)
            @unknown default: break
            }
        }
    }
}
