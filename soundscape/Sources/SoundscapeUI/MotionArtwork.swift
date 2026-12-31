import SoundscapeKit
import SwiftUI

/// Where a scene is in its loop. A change of speed goes on from the same picture instead of jumping.
struct MotionPace: Equatable {
    /// Seconds of one loop at the middle speed. Every movement in a scene fits into it a whole number of times.
    static let loop: TimeInterval = 96
    private var rate: Double
    private var offset: TimeInterval = 0

    init(speed: Double) { rate = Self.rate(speed) }

    static func rate(_ speed: Double) -> Double { 0.3 + 1.4 * min(max(speed, 0), 1) }

    /// 0..<1 for a time of the `VisualClock`.
    func phase(at sceneTime: TimeInterval) -> Double {
        let turns = (offset + sceneTime * rate) / Self.loop
        return turns - turns.rounded(.down)
    }

    mutating func setSpeed(_ speed: Double, at sceneTime: TimeInterval) {
        let next = Self.rate(speed)
        offset += sceneTime * (rate - next)
        rate = next
    }
}

/// The scene parameters as plain numbers, so a test can check the maths without a picture.
struct MotionField {
    /// Position in the loop, 0..<1.
    let phase: Double
    let density: Double
    /// 0...1 for each band of the sound that plays, already scaled by the reaction and the fade.
    let bands: BandLevels

    /// The still picture of Reduce Motion and Low Power Mode.
    static let stillPhase = 0.137

    init(phase: Double, density: Double, snapshot: AudioVisualSnapshot = AudioVisualSnapshot(), response: Double = 0) {
        self.phase = phase
        self.density = min(max(density, 0), 1)
        var levels = BandLevels()
        for i in 0..<BandLevels.count {
            // Bands of quiet music stay below 0.3. The root opens that range.
            levels[i] = Float(min(max(Double(snapshot.band(i)), 0), 1).squareRoot() * min(max(response, 0), 1))
        }
        bands = levels
    }

    func band(_ index: Int) -> Double { Double(bands[index % BandLevels.count]) }
    var bass: Double { (band(0) + band(1) + band(2)) / 3 }

    /// A sine that fits into the loop `turns` times.
    func wave(_ turns: Int, _ shift: Double = 0) -> Double {
        sin(2 * .pi * (Double(turns) * phase + shift))
    }

    /// A sawtooth that fits into the loop `turns` times.
    func cycle(_ turns: Int, _ shift: Double = 0) -> Double {
        Self.fraction(Double(turns) * phase + shift)
    }

    static func fraction(_ x: Double) -> Double { x - x.rounded(.down) }

    /// 0 at both ends of a cycle, so a part that starts again is never seen to jump.
    static func swell(_ x: Double) -> Double { sin(.pi * min(max(x, 0), 1)) }

    /// A fixed, irregular number for part `i`, 0..<1.
    static func noise(_ i: Int, _ seed: Double) -> Double {
        fraction(sin(Double(i) * 12.9898 + seed * 78.233) * 43758.5453)
    }

    /// Even but irregular places for dot `i`. The R2 sequence spreads them, the noise hides its lattice.
    static func place(_ i: Int) -> CGPoint {
        CGPoint(x: fraction(0.5 + Double(i) * 0.7548776662 + 0.13 * noise(i, 1)),
                y: fraction(0.5 + Double(i) * 0.5698402910 + 0.13 * noise(i, 2)))
    }

    // MARK: Flow

    static let streams = 12
    /// The length of the light behind the head of a stream, as a part of the way out.
    static let tail = 0.62

    var flowLines: Int { Self.streams * Int((4 + 9 * density).rounded()) }

    /// The angle of a line after the part `s` (0...1) of its way out. Neighbours come close but never cross:
    /// the derivative over `start` stays positive.
    func flowAngle(start: Double, s: Double) -> Double {
        start + 0.62 * s * s
            + s * (0.29 + 0.03 * bass) * sin(2 * start + 2.4 * s + 2 * .pi * phase)
            + s * 0.10 * sin(3 * start - 3.6 * s - 2 * .pi * phase + 1.3)
    }

    /// The head of a stream on its way out. It ends beyond the picture, with the whole tail.
    func flowHead(stream: Int) -> Double {
        cycle(6, Self.fraction(Double(stream) * 0.6180339887)) * (1 + Self.tail)
    }

    // MARK: Arcs

    var arcCount: Int { Int((5 + 6 * density).rounded()) }

    /// How far arc `i` has risen, 0..<1.
    func arcRise(_ i: Int) -> Double { cycle(2, Double(i) / Double(arcCount)) }

    // MARK: Rings

    var discCount: Int { Int((3 + 3 * density).rounded()) }

    /// The heart of the scene beats every five seconds at the middle speed. The fastest setting stays far below 3 Hz.
    static let beats = 18

    // MARK: Drift

    var dotCount: Int { Int((60 + 190 * density).rounded()) }

    /// The place of dot `i`, from 0 to 1 over the picture and a little beyond its sides.
    func dot(_ i: Int) -> CGPoint {
        let home = Self.place(i)
        let depth = i % 3
        let along = Self.fraction(home.x + Double(depth == 0 ? 2 : 1) * phase) * 1.12 - 0.06
        let bob = 0.022 * wave(1 + i % 2, home.x) + 0.012 * wave(3, home.y)
        return CGPoint(x: along, y: home.y + bob)
    }
}

/// Draws one frame of a motion scene. Every position is a function of the phase, so the loop has no seam.
struct MotionArtwork: View {
    let look: MotionLook
    let mode: SoundscapeMode
    let dark: Bool
    let field: MotionField
    /// 0 is the paused look, 1 the playing look.
    let energy: Double
    let progress: Double?
    let breathScale: Double?
    /// The orb centre in the canvas's own coordinates.
    let focus: CGPoint?
    var asynchronous = false

    var body: some View {
        Canvas(rendersAsynchronously: asynchronous) { context, size in
            draw(in: &context, size: size)
        }
    }

    // MARK: Colours

    /// Cool, neutral or warm ink. It is light on the dark ground and dark on the light one.
    static func ink(warmth: Double, dark: Bool) -> Color.Resolved {
        let cool: SIMD3<Double> = dark ? [0.80, 0.89, 1.0] : [0.16, 0.26, 0.40]
        let plain: SIMD3<Double> = dark ? [0.97, 0.97, 0.98] : [0.22, 0.25, 0.30]
        let warm: SIMD3<Double> = dark ? [1.0, 0.86, 0.68] : [0.42, 0.27, 0.16]
        let c = warmth < 0.5 ? cool + (plain - cool) * (warmth * 2) : plain + (warm - plain) * (warmth * 2 - 1)
        return Color(red: c.x, green: c.y, blue: c.z).resolve(in: EnvironmentValues())
    }

    static func ground(dark: Bool) -> Color {
        dark ? Color(red: 0.020, green: 0.024, blue: 0.034) : Color(red: 0.952, green: 0.960, blue: 0.970)
    }

    /// A dark ground in the colours of the sound, for a picture that stands on a page.
    static func vividGround(_ mode: SoundscapeMode) -> LinearGradient {
        LinearGradient(colors: [ground(dark: true).mix(with: mode.accentColor, by: 0.34), ground(dark: true).mix(with: mode.secondaryColor, by: 0.5)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var ink: Color { Color(Self.ink(warmth: look.warmth, dark: dark)) }
    private var accent: Color { dark ? mode.accentColor : mode.accentColor.readable(in: .light) }
    /// A paused scene rests in the background.
    private var strength: Double { (0.6 + 0.4 * energy) * (dark ? 1 : 0.85) }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let center = focus ?? CGPoint(x: size.width / 2, y: size.height / 2)
        let orb = min(min(size.width, size.height) * 0.25, 155)
        context.drawLayer { layer in
            layer.opacity = strength
            switch look.scene {
            case .automatic, .circles, .stars, .rain, .waves, .forest, .fire: break
            case .flow: flow(in: &layer, size: size, center: center, orb: orb)
            case .arcs: arcs(in: &layer, size: size, center: center)
            case .rings: rings(in: &layer, center: center, orb: orb)
            case .drift: drift(in: &layer, size: size, center: center)
            }
        }
        if let breathScale { breath(in: &context, center: center, radius: orb * (0.62 + 0.62 * breathScale)) }
        if let progress, progress > 0 {
            SessionRing(mode: mode, dark: dark, energy: energy)
                .draw(in: &context, center: center, radius: orb * 1.48, progress: min(progress, 1))
        }
    }

    private func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
    }

    // MARK: Flow

    private func flow(in context: inout GraphicsContext, size: CGSize, center: CGPoint, orb: CGFloat) {
        let far = hypot(max(center.x, size.width - center.x), max(center.y, size.height - center.y))
        let inner = orb * 0.62, count = field.flowLines, steps = 26
        var streams = [Path](repeating: Path(), count: MotionField.streams)
        for line in 0..<count {
            let start = 2 * .pi * Double(line) / Double(count)
            var points: [CGPoint] = []
            points.reserveCapacity(steps + 1)
            for step in 0...steps {
                let s = Double(step) / Double(steps)
                let angle = field.flowAngle(start: start, s: s)
                let radius = inner + (far - inner) * s
                points.append(CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
            }
            // Neighbouring lines belong to different streams, so the light arrives scattered.
            streams[line * 5 % MotionField.streams].addSmoothLine(points)
        }

        func shading(_ color: Color, _ stops: [(at: Double, alpha: Double)]) -> GraphicsContext.Shading {
            .radialGradient(Gradient(stops: stops.map { .init(color: color.opacity($0.alpha), location: $0.at) }),
                            center: center, startRadius: inner, endRadius: far)
        }

        let rest = dark ? 0.17 : 0.20
        var all = Path()
        for stream in streams { all.addPath(stream) }
        context.stroke(all, with: shading(ink, [(0, 0), (0.10, rest), (0.55, rest * 0.7), (1, rest * 0.35)]), lineWidth: 0.6)

        for (index, stream) in streams.enumerated() {
            let head = field.flowHead(stream: index)
            let light = (0.62 + 0.38 * field.band(index)) * min(head / 0.12, 1)
            let color = index == 3 || index == 8 ? accent : ink
            context.stroke(stream, with: shading(color, Self.light(head: head, peak: light)),
                           lineWidth: 0.9 + 0.5 * field.band(index))
        }
    }

    /// The light of a stream: a soft front at `head` and a long tail towards the middle.
    /// Gradient stops must stay inside 0...1, so the ends are cut exactly on the curve.
    static func light(head: Double, peak: Double) -> [(at: Double, alpha: Double)] {
        let tail = MotionField.tail
        let curve: [(at: Double, alpha: Double)] = [
            (head - tail, 0), (head - tail * 0.55, 0.22), (head - tail * 0.18, 0.78),
            (head - tail * 0.08, 1), (head, 0)
        ]
        func value(_ x: Double) -> Double {
            guard x > curve[0].at, x < head else { return 0 }
            for (a, b) in zip(curve, curve.dropFirst()) where x <= b.at {
                return a.alpha + (b.alpha - a.alpha) * (x - a.at) / (b.at - a.at)
            }
            return 0
        }
        let middle = curve.filter { $0.at > 0 && $0.at < 1 }
        let inside = 0.07
        // Each line grows out of the dark middle.
        return ([(at: 0, alpha: 0), (at: inside, alpha: value(inside))] + middle.filter { $0.at > inside } + [(at: 1, alpha: value(1))])
            .map { (at: $0.at, alpha: $0.alpha * peak) }
    }

    // MARK: Arcs

    private func arcs(in context: inout GraphicsContext, size: CGSize, center: CGPoint) {
        let base = max(size.width * 0.72, size.height * 0.46)
        let order = (0..<field.arcCount).map { (index: $0, rise: field.arcRise($0)) }.sorted { $0.rise > $1.rise }
        let paper = Self.ground(dark: dark).resolve(in: EnvironmentValues())
        let light = Self.ink(warmth: look.warmth, dark: dark)
        for (index, rise) in order {
            let kind = MotionField.fraction(Double(index) * 0.6180339887)
            let radius = base * (0.86 + 0.42 * kind)
            let sway = (kind - 0.5) * size.width * 0.42 + field.wave(1, kind) * size.width * 0.035
            let top = size.height * (1.06 - 0.98 * rise)
            let middle = CGPoint(x: center.x + sway, y: top + radius)
            let shape = circle(middle, radius)
            // Each arc covers the ones behind it a little, like stacked paper. Cover and glow are one fill:
            // these are the largest surfaces of all scenes, and each one costs graphics time.
            let presence = min(rise / 0.08, 1) * min((1 - rise) / 0.45, 1)
            func layer(_ glow: Double) -> Color {
                let cover = 0.62 * presence * (1 - glow), alpha = cover + glow
                guard alpha > 0 else { return .clear }
                func mix(_ ink: Float, _ ground: Float) -> Double { (Double(ink) * glow + Double(ground) * cover) / alpha }
                return Color(red: mix(light.red, paper.red), green: mix(light.green, paper.green),
                             blue: mix(light.blue, paper.blue), opacity: alpha)
            }
            let glow = (dark ? 0.24 : 0.17) * (0.75 + 0.55 * field.band(index)) * presence
            context.fill(shape, with: .radialGradient(
                Gradient(stops: [.init(color: layer(0), location: 0), .init(color: layer(glow * 0.22), location: 0.55),
                                 .init(color: layer(glow), location: 1)]),
                center: middle, startRadius: radius * 0.52, endRadius: radius))
            let edge = index % 4 == 1 ? accent : ink
            context.stroke(shape, with: .linearGradient(
                Gradient(colors: [edge.opacity((dark ? 0.62 : 0.50) * presence), edge.opacity(0)]),
                startPoint: CGPoint(x: middle.x, y: top), endPoint: CGPoint(x: middle.x, y: top + radius * 0.55)), lineWidth: 0.9)
        }
    }

    // MARK: Rings

    private func rings(in context: inout GraphicsContext, center: CGPoint, orb: CGFloat) {
        // Wide orbits give the discs a place to belong to.
        for orbit in 0..<4 {
            let radius = orb * (1.18 + 0.62 * Double(orbit) + 0.02 * field.wave(1, Double(orbit) * 0.23))
            context.stroke(circle(center, radius), with: .color(ink.opacity(0.17 - 0.032 * Double(orbit))), lineWidth: 0.7)
        }

        for index in 0..<field.discCount {
            let kind = Double(index) / Double(field.discCount)
            let turns = index.isMultiple(of: 2) ? 1 : -1
            let angle = 2 * .pi * (Double(turns) * field.phase + kind)
            let distance = orb * (0.52 + 0.13 * field.wave(2, kind))
            let place = CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
            let radius = orb * (0.78 + 0.34 * MotionField.fraction(Double(index) * 0.618)) * (1 + 0.10 * field.band(index))
            let color = index == 1 ? accent : ink
            context.fill(circle(place, radius), with: .radialGradient(
                Gradient(stops: [.init(color: color.opacity(0.015), location: 0), .init(color: color.opacity(0.055), location: 0.7),
                                 .init(color: color.opacity(0.15), location: 1)]),
                center: place, startRadius: 0, endRadius: radius))
            context.stroke(circle(place, radius), with: .color(color.opacity(0.52)), lineWidth: 0.8)
        }

        // One dot travels on the second orbit and beats slowly. A faint ring leaves it with each beat.
        let beat = field.cycle(MotionField.beats)
        let angle = 2 * .pi * (3 * field.phase - 0.12)
        let track = orb * (1.80 + 0.02 * field.wave(1, 0.23))
        let place = CGPoint(x: center.x + cos(angle) * track, y: center.y + sin(angle) * track)
        let pulse = 0.5 + 0.5 * cos(2 * .pi * beat)
        let radius = orb * 0.030 * (1 + 0.28 * pulse + 0.5 * field.bass)
        context.fill(circle(place, radius * 6), with: .radialGradient(
            Gradient(colors: [accent.opacity(0.30 + 0.12 * pulse), .clear]), center: place, startRadius: 0, endRadius: radius * 6))
        context.stroke(circle(place, radius * (1 + 6.5 * beat)), with: .color(accent.opacity(0.42 * (1 - beat) * min(beat / 0.1, 1))),
                       lineWidth: 0.8)
        context.fill(circle(place, radius), with: .color(dark ? .white : accent))
    }

    // MARK: Drift

    private func drift(in context: inout GraphicsContext, size: CGSize, center: CGPoint) {
        let unit = min(max(min(size.width, size.height) / 390, 0.35), 1.5)
        let spark = mode.accentColor
        // Three large, blurred lights far in front of the others give the picture depth.
        for i in 0..<3 {
            let home = MotionField.place(400 + i)
            let along = MotionField.fraction(home.x + field.phase) * 1.8 - 0.4
            let point = CGPoint(x: along * size.width, y: (home.y + 0.03 * field.wave(1, home.x)) * size.height)
            let radius = unit * (62 + 34 * Double(i)) * (1 + 0.08 * field.band(i))
            context.fill(circle(point, radius), with: .radialGradient(
                Gradient(stops: [.init(color: (i == 1 ? spark : ink).opacity(0.075), location: 0),
                                 .init(color: (i == 1 ? spark : ink).opacity(0.045), location: 0.6), .init(color: .clear, location: 1)]),
                center: point, startRadius: 0, endRadius: radius))
        }

        // Dots of one depth and one twinkle share a path, so a frame has few fills.
        let twinkles = 4
        var groups = [Path](repeating: Path(), count: 3 * twinkles)
        for i in 0..<field.dotCount {
            let spot = field.dot(i)
            let point = CGPoint(x: spot.x * size.width, y: spot.y * size.height)
            let depth = i % 3
            if i % 13 == 5 {
                let level = field.band(i)
                let radius = unit * (2.3 + 1.5 * MotionField.fraction(Double(i) * 0.37)) * (1 + 0.45 * level)
                let halo = radius * 5.5
                let alpha = 0.72 + 0.20 * field.wave(3, Double(i) * 0.21)
                context.fill(circle(point, halo), with: .radialGradient(
                    Gradient(colors: [spark.opacity(0.26 * alpha), .clear]), center: point, startRadius: 0, endRadius: halo))
                context.fill(circle(point, radius), with: .color(spark.opacity(alpha)))
                continue
            }
            let size = [2.5, 1.45, 0.85][depth] * (0.8 + 0.5 * MotionField.noise(i, 3))
            let radius = unit * size * (1 + 0.55 * field.band(depth * 2 + 1))
            groups[depth * twinkles + (i / 3) % twinkles].addEllipse(
                in: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
        }
        for depth in 0..<3 {
            for twinkle in 0..<twinkles {
                let shine = 0.74 + 0.26 * field.wave(4 + twinkle, Double(twinkle) * 0.25 + Double(depth) * 0.1)
                context.fill(groups[depth * twinkles + twinkle], with: .color(ink.opacity([0.34, 0.60, 0.78][depth] * shine)))
            }
        }
    }

    // MARK: Breathing

    private func breath(in context: inout GraphicsContext, center: CGPoint, radius: CGFloat) {
        context.fill(circle(center, radius), with: .radialGradient(
            Gradient(colors: [accent.opacity(0.04), accent.opacity(0.20 * energy)]), center: center, startRadius: 0, endRadius: radius))
        context.stroke(circle(center, radius), with: .color(accent.opacity(0.30 + 0.45 * energy)), lineWidth: 1.4)
    }
}

extension Path {
    /// Adds an open curve through the middles of the points, with each point as a control point.
    mutating func addSmoothLine(_ points: [CGPoint]) {
        guard points.count > 2 else { return }
        move(to: points[0])
        for i in 1..<(points.count - 1) {
            addQuadCurve(to: CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2),
                         control: points[i])
        }
        addLine(to: points[points.count - 1])
    }
}
