import SoundscapeKit
import SwiftUI

/// Eases the artwork into and out of motion. Scene time integrates the energy, so a pause
/// glides to a stop and Play continues from the same frame instead of jumping.
struct VisualClock: Equatable {
    static let fade: TimeInterval = 1.2
    private var anchor: TimeInterval
    private var anchorScene: TimeInterval
    private var from: Double
    private var to: Double

    /// Starts still and eases towards the playing state, so the scene fades in when it appears.
    init(playing: Bool, at now: TimeInterval) {
        anchor = now
        anchorScene = 0
        from = 0
        to = playing ? 1 : 0
    }

    private func progress(at now: TimeInterval) -> Double {
        min(max((now - anchor) / Self.fade, 0), 1)
    }

    /// 0 is the paused look, 1 the playing look.
    func energy(at now: TimeInterval) -> Double {
        let u = progress(at: now)
        return from + (to - from) * u * u * (3 - 2 * u)
    }

    /// Time in the scene. It runs at `energy` times the wall clock.
    func sceneTime(at now: TimeInterval) -> TimeInterval {
        let elapsed = max(now - anchor, 0)
        let u = min(elapsed / Self.fade, 1)
        // The integral of the smoothstep 3u² − 2u³ is u³ − u⁴/2.
        let eased = Self.fade * (from * u + (to - from) * (u * u * u - u * u * u * u / 2))
        return anchorScene + eased + max(elapsed - Self.fade, 0) * to
    }

    mutating func retarget(playing: Bool, at now: TimeInterval) {
        let target: Double = playing ? 1 : 0
        guard target != to else { return }
        anchorScene = sceneTime(at: now)
        from = energy(at: now)
        anchor = now
        to = target
    }
}

/// Says when moving artwork must stand still: nobody sees it, or the owner or the system asks for less.
@MainActor
@propertyWrapper
struct ArtworkMoves: DynamicProperty {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.systemPrefersReducedResourceUsage) private var reducedResources
    @State private var device = DeviceState.shared

    var wrappedValue: Bool {
        Self.allowed(visible: scenePhase == .active && !device.screenIsDark, reduceMotion: reduceMotion,
                     reducedResources: reducedResources, lowPower: device.savesPower)
    }

    static func allowed(visible: Bool, reduceMotion: Bool, reducedResources: Bool, lowPower: Bool) -> Bool {
        visible && !reduceMotion && !reducedResources && !lowPower
    }
}

/// What the device says about its battery and its screen.
@MainActor
@Observable
final class DeviceState {
    static let shared = DeviceState()
    private(set) var savesPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// A Mac keeps its windows active while the display is off. An iPhone tells the scene phase instead.
    private(set) var screenIsDark = false

    private init() {
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            Task { @MainActor in DeviceState.shared.savesPower = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
        #if os(macOS)
        for (name, dark) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in DeviceState.shared.screenIsDark = dark }
            }
        }
        #endif
    }
}

/// Reads the levels of the sound only while the artwork moves. A still picture does not need them.
private struct ReadsLevels: ViewModifier {
    let player: SoundscapePlayer
    let isShown: Bool
    @ArtworkMoves private var moves
    @State private var reads = false

    func body(content: Content) -> some View {
        content
            .onChange(of: moves && isShown, initial: true) { set(moves && isShown) }
            .onDisappear { set(false) }
    }

    private func set(_ wanted: Bool) {
        guard wanted != reads else { return }
        reads = wanted
        if wanted { player.beginVisualizing() } else { player.endVisualizing() }
    }
}

extension View {
    func readsLevels(of player: SoundscapePlayer, isShown: Bool = true) -> some View {
        modifier(ReadsLevels(player: player, isShown: isShown))
    }
}

/// A single canvas and clock drive the whole scene.
public struct SoundscapeVisualizer: View {
    @ArtworkMoves private var moves
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var clock: VisualClock?
    @State private var pace: MotionPace?
    @State private var settled = true
    public let mode: SoundscapeMode
    public let isPlaying: Bool
    public let snapshot: AudioVisualSnapshot
    public let phase: ArcPhase
    public let progress: Double?
    public let breathScale: Double?
    /// The point to center the orb on, in global coordinates. `nil` uses the middle of the view.
    /// The view ignores the safe area, so its middle can sit under a sidebar or toolbar.
    public let focus: CGPoint?
    public let look: MotionLook
    /// Controls lie on the scene. It steps back, so that their text stays easy to read.
    public let dimmed: Bool
    /// Stands on a page like a picture: a dark ground in the colours of the sound.
    let vivid: Bool

    public init(
        mode: SoundscapeMode,
        isPlaying: Bool,
        snapshot: AudioVisualSnapshot,
        phase: ArcPhase,
        progress: Double? = nil,
        breathScale: Double? = nil,
        focus: CGPoint? = nil,
        look: MotionLook = MotionLook(),
        dimmed: Bool = false,
        vivid: Bool = false
    ) {
        self.vivid = vivid
        self.focus = focus
        var look = look
        look.scene = look.scene.shown(for: mode)
        self.look = look
        self.dimmed = dimmed
        self.mode = mode
        self.isPlaying = isPlaying
        self.snapshot = snapshot
        self.phase = phase
        self.progress = progress
        self.breathScale = breathScale
    }

    public var body: some View {
        ZStack {
            backdrop

            // Capped at 30 fps: uncapped, a ProMotion screen redraws this Canvas up to 120 times a second.
            // The clock keeps the canvas running through the fade after a pause, then stops it.
            let running = moves && (isPlaying || !settled)
            GeometryReader { geometry in
                let origin = geometry.frame(in: .global).origin
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !running)) { timeline in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    let clock = clock ?? VisualClock(playing: isPlaying, at: now)
                    ZStack {
                        artwork(at: clock.sceneTime(at: now), energy: clock.energy(at: now),
                                origin: origin, animated: moves)
                            .id(Picture(mode: mode, scene: look.scene))
                            .transition(.opacity)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: Picture(mode: mode, scene: look.scene))
                }
                .opacity(dimmed && look.scene.isAdjustable ? 0.72 : 1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .onAppear {
            if clock == nil { clock = VisualClock(playing: isPlaying, at: Date.timeIntervalSinceReferenceDate) }
            if pace == nil { pace = MotionPace(speed: look.speed) }
        }
        .onChange(of: look.speed) { _, speed in
            let now = Date.timeIntervalSinceReferenceDate
            pace?.setSpeed(speed, at: clock?.sceneTime(at: now) ?? 0)
        }
        .onChange(of: isPlaying) { _, playing in
            clock?.retarget(playing: playing, at: Date.timeIntervalSinceReferenceDate)
        }
        .task(id: isPlaying) {
            settled = false
            try? await Task.sleep(for: .seconds(VisualClock.fade + 0.1))
            if !Task.isCancelled { settled = true }
        }
    }

    private struct Picture: Hashable {
        let mode: SoundscapeMode
        let scene: MotionScene
    }

    /// The still ground behind the canvas. It follows the sound and light or dark.
    @ViewBuilder
    private var backdrop: some View {
        if vivid || (colorScheme == .dark && look.scene.isAdjustable) {
            MotionArtwork.vividGround(mode)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: mode)
        } else if !look.scene.isAdjustable {
            RadialGradient(
                colors: colorScheme == .dark
                    ? [
                        mode.accentColor.opacity(isPlaying ? 0.24 : 0.12),
                        mode.secondaryColor.opacity(isPlaying ? 0.34 : 0.18),
                        Color(red: 0.025, green: 0.032, blue: 0.055)
                    ]
                    : [
                        mode.accentColor.opacity(isPlaying ? 0.22 : 0.12),
                        mode.secondaryColor.opacity(isPlaying ? 0.14 : 0.07),
                        Color(red: 0.94, green: 0.96, blue: 0.99)
                    ],
                center: .center,
                startRadius: 20,
                endRadius: 420
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: mode)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: isPlaying)
        } else {
            // The motion scenes need a calm, almost empty ground.
            LinearGradient(colors: [MotionArtwork.ground(dark: colorScheme == .dark),
                                    MotionArtwork.ground(dark: colorScheme == .dark).mix(with: mode.accentColor, by: colorScheme == .dark ? 0.10 : 0.13)],
                           startPoint: .top, endPoint: .bottom)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: mode)
        }
    }

    /// One frame of the scene. Without motion the frame ignores time and audio, so it stays still.
    @ViewBuilder
    func artwork(at time: TimeInterval, energy: Double = 1, origin: CGPoint, animated: Bool) -> some View {
        let shown = animated ? energy : (isPlaying ? 1 : 0)
        let center = focus.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
        if !look.scene.isAdjustable {
            SoundscapeArtwork(
                scene: look.scene,
                mode: mode,
                dark: colorScheme == .dark,
                time: animated ? time : 0,
                energy: shown,
                reactive: animated,
                snapshot: snapshot,
                progress: progress,
                breathScale: breathScale,
                focus: center
            )
        } else {
            let phase = animated ? (pace ?? MotionPace(speed: look.speed)).phase(at: time) : MotionField.stillPhase
            MotionArtwork(
                look: look, mode: mode, dark: colorScheme == .dark,
                field: MotionField(phase: phase, density: look.density, snapshot: snapshot,
                                   response: animated ? look.reaction * energy : 0),
                energy: shown, progress: progress, breathScale: breathScale, focus: center, asynchronous: animated
            )
        }
    }
}

/// Draws one of the scenes without settings, and the session ring.
struct SoundscapeArtwork: View {
    let scene: MotionScene
    let mode: SoundscapeMode
    let dark: Bool
    let time: TimeInterval
    /// 0 is the paused look, 1 the playing look. Values between blend the two.
    let energy: Double
    /// Audio levels move the scene only while it animates.
    let reactive: Bool
    let snapshot: AudioVisualSnapshot
    let progress: Double?
    let breathScale: Double?
    /// The orb center in the canvas's own coordinates.
    let focus: CGPoint?

    var body: some View {
        Canvas(rendersAsynchronously: reactive) { context, size in
            draw(in: &context, size: size)
        }
    }

    /// Blends a paused value into a playing value.
    private func blend(_ paused: Double, _ playing: Double) -> Double {
        paused + (playing - paused) * energy
    }

    private func fraction(_ value: Double) -> Double { value - floor(value) }

    /// Sparks, stars and drops grow with the picture, so a full screen looks as rich as a tile.
    private func growth(_ size: CGSize) -> CGFloat { min(max(min(size.width, size.height) / 180, 1), 2.4) }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let t = time
        let center = focus ?? CGPoint(x: size.width / 2, y: size.height / 2)
        let minDim = min(size.width, size.height)
        let orbRadius = min(minDim * 0.25, 155)
        let rms = reactive ? CGFloat(Double(snapshot.rms) * energy) : 0
        let breath: CGFloat = if !reactive {
            0
        } else if let breathScale {
            CGFloat((breathScale - 0.5) * 0.34 * energy)
        } else {
            CGFloat(sin(t * breathSpeed) * 0.055 * energy)
        }

        let drift = CGPoint(x: center.x + cos(t * 0.18) * orbRadius * 0.46,
                            y: center.y + sin(t * 0.14) * orbRadius * 0.38)
        let halo = orbRadius * (2.45 + rms * 0.45)
        context.fill(
            Path(ellipseIn: CGRect(x: drift.x - halo, y: drift.y - halo, width: 2 * halo, height: 2 * halo)),
            with: .radialGradient(
                Gradient(colors: [mode.accentColor.opacity(blend(0.10, 0.19)), .clear]),
                center: drift, startRadius: 0, endRadius: halo
            )
        )

        switch scene {
        case .circles:
            // A sound for the night gets no comets.
            if mode.anchor != .sleep { drawOrbits(in: &context, center: center, radius: orbRadius, time: t, rms: rms) }
            drawContours(in: &context, center: center, radius: orbRadius * (1 + breath + rms * 0.20), time: t)
        case .waves:
            drawOcean(in: &context, size: size, center: center, time: t, rms: rms)
        case .fire:
            drawFireplace(in: &context, size: size, center: center, time: t, rms: rms)
        case .rain:
            drawRain(in: &context, size: size, time: t)
        case .forest:
            drawForest(in: &context, size: size, time: t, rms: rms)
        case .stars:
            drawStarlight(in: &context, size: size, center: center, time: t)
        case .automatic, .flow, .arcs, .rings, .drift:
            break
        }

        if let progress, progress > 0 {
            SessionRing(mode: mode, dark: dark, energy: energy)
                .draw(in: &context, center: center, radius: orbRadius * 1.48, progress: min(progress, 1))
        }
    }

    // MARK: - Fields

    /// A shared wave travels through the contours. The middle stays open for Play.
    private func drawContours(in context: inout GraphicsContext, center: CGPoint, radius: CGFloat, time: TimeInterval) {
        let rings = mode.anchor == .sleep ? 2 : 4
        for layer in 0..<rings {
            let depth = Double(layer) / Double(rings - 1)
            let radius = radius * (0.72 + depth * 0.55)
            let path = contour(center: center, radius: radius, time: time, layer: layer)
            let veil = blend(0.08, 0.16) * (1 - 0.65 * depth)
            context.fill(path, with: .radialGradient(
                Gradient(colors: [.clear, mode.accentColor.opacity(veil), mode.secondaryColor.opacity(veil * 0.5)]),
                center: center, startRadius: radius * 0.15, endRadius: radius * 1.05
            ))
            let ink = layer == 0 ? (dark ? Color.white : mode.accentColor) : mode.accentColor
            let opacity = (dark ? blend(0.46, 0.70) : blend(0.54, 0.78)) * (1 - 0.60 * depth)
            context.stroke(path, with: .color(ink.opacity(opacity)), lineWidth: layer == 0 ? 1.5 : 1)
        }
    }

    /// Two counter-rotating rings of comets. The outer track stays free for elapsed time.
    private func drawOrbits(in context: inout GraphicsContext, center: CGPoint, radius: CGFloat,
                            time: TimeInterval, rms: CGFloat) {
        let pieces = 7
        for ring in 0..<2 {
            let speed = ring == 0 ? 0.31 : -0.22
            let direction: Double = speed > 0 ? 1 : -1
            let distance = radius * (ring == 0 ? 1.14 : 1.36)
            let length = 0.46 + Double(rms) * 0.40
            let base = blend(0.28, 0.66)
            for comet in 0..<3 {
                let head = time * speed + Double(ring) * 1.8 + Double(comet) * 2 * .pi / 3
                // The tail fades and thins behind the head.
                for piece in 0..<pieces {
                    let near = Double(piece + 1) / Double(pieces)
                    let from = head - direction * length * (1 - Double(piece) / Double(pieces))
                    let to = head - direction * length * (1 - near)
                    var arc = Path()
                    arc.addArc(center: center, radius: distance, startAngle: .radians(min(from, to)),
                               endAngle: .radians(max(from, to)), clockwise: false)
                    context.stroke(arc, with: .color(mode.accentColor.opacity(base * pow(near, 1.6))),
                                   style: StrokeStyle(lineWidth: 0.8 + 1.6 * near, lineCap: .round))
                }
                let tip = CGPoint(x: center.x + cos(head) * distance, y: center.y + sin(head) * distance)
                let glow: CGFloat = 6 + rms * 6
                context.fill(Path(ellipseIn: CGRect(x: tip.x - glow, y: tip.y - glow, width: 2 * glow, height: 2 * glow)),
                             with: .radialGradient(Gradient(colors: [mode.accentColor.opacity(base * 0.7), .clear]),
                                                   center: tip, startRadius: 0, endRadius: glow))
            }
        }
    }

    private func drawStarlight(in context: inout GraphicsContext, size: CGSize, center: CGPoint, time t: TimeInterval) {
        let count = 54
        let spreadX = size.width * 0.46
        let spreadY = size.height * 0.46
        for i in 0..<count {
            let seed = Double(i) * 1.6180339
            let fx = sin(seed * 3.1 + t * 0.11 * (i.isMultiple(of: 2) ? 1 : -1))
            let fy = cos(seed * 4.7 + t * 0.08)
            let point = CGPoint(x: center.x + CGFloat(fx) * spreadX, y: center.y + CGFloat(fy) * spreadY)
            let band = reactive ? Double(snapshot.band(i % BandLevels.count)) * energy : 0
            let magnitude = fraction(seed * 7.7)
            let radius = growth(size) * CGFloat(3 + magnitude * magnitude * 11) * (1.0 + CGFloat(band) * 0.55)
            let twinkle = 0.65 + 0.35 * sin(t * (0.6 + fraction(seed * 2.3) * 0.7) + seed)
            let alpha = min(blend(0.30, 0.42) + band * 0.30, 0.8) * twinkle
            context.fill(
                Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(Gradient(colors: [mode.accentColor.opacity(alpha), .clear]),
                                      center: point, startRadius: 0, endRadius: radius)
            )
            let core = radius * 0.15
            context.fill(Path(ellipseIn: CGRect(x: point.x - core, y: point.y - core, width: core * 2, height: core * 2)),
                         with: .color((dark ? Color.white : mode.accentColor).opacity(min(alpha * 2, 0.95))))
            // The large stars glint: a fine cross at the brightest moment of their twinkle.
            if magnitude > 0.72 {
                let reach = radius * CGFloat(0.7 + twinkle)
                var cross = Path()
                cross.move(to: CGPoint(x: point.x - reach, y: point.y))
                cross.addLine(to: CGPoint(x: point.x + reach, y: point.y))
                cross.move(to: CGPoint(x: point.x, y: point.y - reach))
                cross.addLine(to: CGPoint(x: point.x, y: point.y + reach))
                context.stroke(cross, with: .color((dark ? Color.white : mode.accentColor).opacity(alpha * 0.9 * twinkle)),
                               lineWidth: 0.6)
            }
        }
    }

    private func drawOcean(in context: inout GraphicsContext, size: CGSize, center: CGPoint,
                           time t: TimeInterval, rms: CGFloat) {
        let steps = 36
        for wave in 0..<4 {
            let yBase = size.height * (0.38 + CGFloat(wave) * 0.12)
            let amp = (12.0 + Double(rms) * 22.0) * blend(0.35, 1.0)
            let speed = 0.52 + Double(wave) * 0.12
            var points: [CGPoint] = []
            points.reserveCapacity(steps + 1)
            for s in 0...steps {
                let frac = Double(s) / Double(steps)
                let swell = sin(frac * .pi * 3.0 + t * speed + Double(wave) * 0.9)
                let chop = sin(frac * .pi * 7.0 - t * speed * 1.7 + Double(wave)) * 0.18
                points.append(CGPoint(x: CGFloat(frac) * size.width, y: yBase + CGFloat((swell + chop) * amp)))
            }
            let crest = smoothLine(points)
            var body = crest
            body.addLine(to: CGPoint(x: size.width, y: size.height))
            body.addLine(to: CGPoint(x: 0, y: size.height))
            body.closeSubpath()
            context.fill(body, with: .linearGradient(
                Gradient(colors: [mode.accentColor.opacity(blend(0.12, 0.20)), mode.secondaryColor.opacity(0.05), .clear]),
                startPoint: CGPoint(x: center.x, y: yBase - 20),
                endPoint: CGPoint(x: center.x, y: size.height)
            ))
            // Foam along the crest, brighter on the near waves.
            let foam = blend(0.22, 0.46) * (0.5 + 0.5 * Double(wave) / 3)
            context.stroke(crest, with: .color((dark ? Color.white : mode.accentColor).opacity(foam)), lineWidth: 1)
        }
    }

    private func drawFireplace(in context: inout GraphicsContext, size: CGSize, center: CGPoint,
                               time t: TimeInterval, rms: CGFloat) {
        // The hearth glows from below the frame.
        let hearth = CGPoint(x: center.x, y: size.height * 1.04)
        let reach = max(size.width * 0.8, size.height * 0.5)
        // A full circle, so the gradient reaches clear before the edge.
        context.fill(Path(ellipseIn: CGRect(x: hearth.x - reach, y: hearth.y - reach, width: 2 * reach, height: 2 * reach)),
                     with: .radialGradient(
                        Gradient(colors: [Color(red: 1.0, green: 0.48, blue: 0.18).opacity(blend(0.42, 0.55 + Double(rms) * 0.30)), .clear]),
                        center: hearth, startRadius: 0, endRadius: reach))

        for i in 0..<56 {
            let seed = Double(i) * 1.371
            let rise = 0.12 + 0.10 * fraction(seed * 0.71)
            let cycle = fraction(t * rise + MotionField.noise(i, 4))
            let sway = sin(seed * 7.1 + t * (0.8 + fraction(seed) * 0.6)) * Double(size.width) * 0.12 * cycle
            let x = center.x + CGFloat((fraction(seed * 0.618) - 0.5) * Double(size.width) * 0.72 + sway)
            let y = size.height * 0.92 - CGFloat(cycle) * size.height * 0.78
            let flicker = 0.7 + 0.3 * sin(t * (6 + fraction(seed * 3) * 5) + seed)
            let r = growth(size) * CGFloat(3 + fraction(seed * 5.3) * 7) * CGFloat(1.0 - cycle * 0.6)
            let alpha = pow(1.0 - cycle, 1.3) * blend(0.55, 0.85 + Double(rms) * 0.15) * flicker
            context.fill(
                Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                with: .radialGradient(
                    Gradient(colors: [Color(red: 1.0, green: 0.72 - cycle * 0.34, blue: 0.30 - cycle * 0.14).opacity(alpha), .clear]),
                    center: CGPoint(x: x, y: y), startRadius: 0, endRadius: r
                )
            )
        }
    }

    /// Three depths of rain. Near drops fall faster, longer and brighter, and ring where they land.
    private func drawRain(in context: inout GraphicsContext, size: CGSize, time t: TimeInterval) {
        let ink = mode.accentColor
        for i in 0..<78 {
            let seed = Double(i) * 2.173
            let depth = Double(i % 3) / 2
            let near = 1 - depth
            let speed = (0.55 + 0.55 * near) * (0.85 + 0.3 * fraction(seed * 0.37))
            let fall = fraction(t * speed + seed)
            let x = CGFloat(fraction(seed * 0.618)) * size.width
            let landing = size.height * CGFloat(0.80 + 0.14 * fraction(seed * 0.29))
            let length = growth(size) * CGFloat(14 + 26 * near)
            let y = CGFloat(fall) * (landing + length) - length
            let slant = growth(size) * CGFloat(2 + 2 * near)
            var line = Path()
            line.move(to: CGPoint(x: x, y: y))
            line.addLine(to: CGPoint(x: x - slant, y: y + length))
            let alpha = blend(0.42, 0.78) * (1 - depth * 0.62)
            context.stroke(line, with: .linearGradient(
                Gradient(colors: [.clear, ink.opacity(alpha)]),
                startPoint: CGPoint(x: x, y: y), endPoint: CGPoint(x: x - slant, y: y + length)
            ), lineWidth: (0.8 + 0.6 * near) * growth(size).squareRoot())

            // The ring of the previous drop spreads while the next one falls.
            if near == 1, fall < 0.18 {
                let ring = CGFloat(fall / 0.18)
                let w = growth(size) * (6 + 30 * ring)
                context.stroke(Path(ellipseIn: CGRect(x: x - slant - w / 2, y: landing - w * 0.14, width: w, height: w * 0.28)),
                               with: .color(ink.opacity(alpha * Double(1 - ring))), lineWidth: 0.8)
            }
        }
    }

    private func drawForest(in context: inout GraphicsContext, size: CGSize, time t: TimeInterval, rms: CGFloat) {
        // Soft light through the canopy.
        for beam in 0..<3 {
            let x0 = size.width * CGFloat(0.12 + 0.28 * Double(beam)) + CGFloat(sin(t * 0.07 + Double(beam)) * 18)
            let top = size.width * 0.07
            var shaft = Path()
            shaft.move(to: CGPoint(x: x0, y: -10))
            shaft.addLine(to: CGPoint(x: x0 + top, y: -10))
            shaft.addLine(to: CGPoint(x: x0 + top * 3.2 + size.height * 0.30, y: size.height))
            shaft.addLine(to: CGPoint(x: x0 + size.height * 0.30, y: size.height))
            shaft.closeSubpath()
            let alpha = blend(0.13, 0.22) * (0.6 + 0.4 * sin(t * 0.2 + Double(beam) * 2.1))
            context.fill(shaft, with: .linearGradient(
                Gradient(colors: [mode.accentColor.opacity(alpha), .clear]),
                startPoint: CGPoint(x: x0, y: 0), endPoint: CGPoint(x: x0, y: size.height * 0.85)
            ))
        }

        for i in 0..<34 {
            let seed = Double(i) * 1.913
            let baseX = CGFloat(fraction(seed * 0.381)) * size.width
            let baseY = CGFloat(fraction(seed * 0.723)) * size.height
            let px = baseX + CGFloat(sin(t * 0.42 + seed) * 22.0)
            let py = baseY + CGFloat(cos(t * 0.32 + seed) * 12.0)
            let r = growth(size) * CGFloat(4 + pow(fraction(seed * 3.1), 2) * 20) * (1.0 + rms * 0.35)
            let alpha = (0.22 + 0.34 * (0.5 + 0.5 * sin(t * 0.75 + seed))) * blend(0.7, 1.0)
            context.fill(
                Path(ellipseIn: CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)),
                with: .radialGradient(Gradient(colors: [mode.accentColor.opacity(alpha), .clear]),
                                      center: CGPoint(x: px, y: py), startRadius: 0, endRadius: r)
            )
        }
    }

    // MARK: - Shapes

    private var breathSpeed: Double {
        switch mode {
        case .energize: 1.35
        case .adaptive, .focus: 1.05
        case .binaural: 0.96
        case .study: 0.85
        case .transit: 0.78
        case .cafe: 0.82
        case .brownNoise: 0.45
        case .relax: 0.72
        case .fireplace: 0.68
        case .forest: 0.64
        case .rain: 0.62
        case .ocean: 0.46
        case .meditate, .nightSky: 0.54
        case .sleep: 0.42
        case .bedside: 0.48
        }
    }

    /// A closed organic ring. Band levels push it out around the circumference.
    private func contour(center: CGPoint, radius: CGFloat, time: TimeInterval, layer: Int) -> Path {
        let count = 64
        let speed = mode == .energize ? 0.44 : 0.24
        let lobes: Double = switch mode.anchor {
        case .adaptive: 5
        case .focus: mode == .study ? 2 : 3
        case .nature: 6
        case .unwind: 4
        case .sleep: 2
        }
        let bandCount = Double(BandLevels.count)
        let phase = time * speed - Double(layer) * 0.55
        var points: [CGPoint] = []
        points.reserveCapacity(count)
        for i in 0..<count {
            let frac = Double(i) / Double(count)
            let angle = frac * .pi * 2.0
            var energy = 0.04
            if reactive {
                // Interpolate the bands around the ring so neighbors blend.
                let position = frac * bandCount
                let low = Int(position) % BandLevels.count
                let high = (low + 1) % BandLevels.count
                let mix = position - floor(position)
                let level = Double(snapshot.bandLevels[low]) * (1 - mix) + Double(snapshot.bandLevels[high]) * mix
                energy = 0.04 + (level - 0.04) * self.energy
            }
            let w1 = sin(angle * lobes + phase)
            let w2 = cos(angle * (lobes + 2) - phase * 0.68)
            let r = radius * CGFloat(1 + (w1 * 0.075 + w2 * 0.035) * (0.64 + min(energy, 0.7)))
            points.append(CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r))
        }
        return smoothLoop(points)
    }

    private func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    /// A closed curve through the midpoints, with each point as a control point. No corners.
    private func smoothLoop(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard let last = points.last, let first = points.first else { return path }
        path.move(to: midpoint(last, first))
        for i in points.indices {
            path.addQuadCurve(to: midpoint(points[i], points[(i + 1) % points.count]), control: points[i])
        }
        path.closeSubpath()
        return path
    }

    /// An open curve from the first to the last point.
    private func smoothLine(_ points: [CGPoint]) -> Path {
        var path = Path()
        guard points.count > 2 else { return path }
        path.move(to: points[0])
        for i in 1..<(points.count - 1) {
            path.addQuadCurve(to: midpoint(points[i], points[i + 1]), control: points[i])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }
}

/// The elapsed part of a timed session, around the orb. Every scene shows it.
struct SessionRing {
    let mode: SoundscapeMode
    let dark: Bool
    let energy: Double

    func draw(in context: inout GraphicsContext, center: CGPoint, radius: CGFloat, progress: Double) {
        var track = Path()
        track.addArc(center: center, radius: radius, startAngle: .zero, endAngle: .degrees(360), clockwise: false)
        context.stroke(track, with: .color(Color.primary.opacity(dark ? 0.10 : 0.12)), lineWidth: 1.5)

        let end = Angle.degrees(-90 + 360 * progress)
        var arc = Path()
        arc.addArc(center: center, radius: radius, startAngle: .degrees(-90), endAngle: end, clockwise: false)
        // The arc brightens towards its head, so the elapsed time reads as a direction.
        let gradient = Gradient(stops: [
            .init(color: mode.accentColor.opacity(0.30), location: 0),
            .init(color: mode.accentColor.opacity(0.90), location: max(progress, 0.001))
        ])
        context.stroke(arc, with: .conicGradient(gradient, center: center, angle: .degrees(-90)),
                       style: StrokeStyle(lineWidth: 2.2, lineCap: .round))

        let head = CGPoint(x: center.x + cos(end.radians) * radius, y: center.y + sin(end.radians) * radius)
        let glow: CGFloat = 9
        context.fill(Path(ellipseIn: CGRect(x: head.x - glow, y: head.y - glow, width: 2 * glow, height: 2 * glow)),
                     with: .radialGradient(Gradient(colors: [mode.accentColor.opacity(0.35 + 0.30 * energy), .clear]),
                                           center: head, startRadius: 0, endRadius: glow))
        context.fill(Path(ellipseIn: CGRect(x: head.x - 2.4, y: head.y - 2.4, width: 4.8, height: 4.8)),
                     with: .color(dark ? .white.opacity(0.9) : mode.accentColor))
    }
}

/// Compact animated orb badge for Menu Bar, Mini-Bar, and Home Dashboard cards.
public struct SoundscapeMiniOrb: View {
    @ArtworkMoves private var moves
    @Environment(\.colorScheme) private var colorScheme
    public let mode: SoundscapeMode
    public let isPlaying: Bool
    public let rms: Float

    public init(mode: SoundscapeMode, isPlaying: Bool, rms: Float = 0.2) {
        self.mode = mode
        self.isPlaying = isPlaying
        self.rms = rms
    }

    public var body: some View {
        let shouldAnimate = isPlaying && moves
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldAnimate)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let pulse = shouldAnimate ? (1.0 + sin(t * 1.4) * 0.04 + Double(rms) * 0.10) : 1.0
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [mode.accentColor.opacity(0.85), mode.secondaryColor.opacity(0.95)],
                            center: .center,
                            startRadius: 2,
                            endRadius: 20
                        )
                    )
                    .scaleEffect(pulse)
                    .shadow(color: mode.accentColor.opacity(isPlaying ? 0.40 : 0.15), radius: isPlaying ? 8 : 3)
                Image(systemName: mode.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }
        }
    }
}
