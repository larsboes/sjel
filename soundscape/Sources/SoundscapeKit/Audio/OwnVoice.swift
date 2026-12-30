import Foundation

/// The renderer of an `OwnSound`. Fixed storage: nothing here allocates or locks after `init`.
/// The slow movement derives from the elapsed audio time, so a new output or a move to another
/// device continues at the same place.
struct OwnVoice {
    private let rate: Double
    private let smoothing: Float
    private let controlInterval: Int
    private var untilControl = 0

    private var tonePhase = 0.0
    private var toneHz = 220.0
    private var toneTargetHz = 220.0
    private var toneGain: Float = 0
    private var toneTarget: Float = 0

    private var pad: OpeningPad
    private var noise: StereoBed
    private var place: StereoBed
    private var texture: NatureVoice
    private var textureGain: Float = 0
    private var textureTarget: Float = 0
    /// Surf and gusts. 1 is a bed that stands still.
    private var movement: Float = 1
    private var movementTarget: Float = 1

    private var beats = InlineArray<4, PulseVoice>(repeating: PulseVoice())
    private var beat = 0
    private var beatGain: Float = 0
    private var beatTarget: Float = 0

    /// A quiet pulse, once a second.
    static let secondsPerBeat = 1.0

    init(rate: Float) {
        self.rate = Double(rate)
        smoothing = 1 - exp(-1 / (0.06 * rate))
        controlInterval = max(1, Int(rate / 100))
        pad = OpeningPad(smoothing: smoothing)
        noise = StereoBed(seeds: (0x2C1B_3C6D, 0x297A_2D39), rate: rate)
        place = StereoBed(seeds: (0x5BD1_E995, 0x1B87_3593), rate: rate)
        texture = NatureVoice(rate: rate)
    }

    /// Jump to a position in the music. The next note is the one after it.
    mutating func seek(frame: Int) {
        beat = Int((Double(frame) / rate / Self.secondsPerBeat).rounded(.up))
        untilControl = 0
    }

    // MARK: - Slow curves

    static func ease(_ x: Double) -> Double {
        let u = min(max(x, 0), 1)
        return u * u * (3 - 2 * u)
    }

    /// The tone starts alone. The pad follows after a few seconds, or at once when there is no tone.
    static func padEntrance(seconds: Double, hasTone: Bool) -> Double {
        hasTone ? ease((seconds - 4) / 10) : ease(seconds / 3)
    }

    /// 0 is a dark pad, 1 an open one.
    static func openness(seconds: Double, sound: OwnSound) -> Double {
        let progress = sound.opening == 0 ? 1 : ease(seconds / Double(sound.opening * 60))
        return (1 - sound.warmth) * progress
    }

    /// The lowest pad note: the pitch of the tone, moved by octaves into 130 to 260 Hz.
    static func padRoot(pitch: Double) -> Double {
        var root = pitch
        while root >= 260 { root /= 2 }
        while root < 130 { root *= 2 }
        return root
    }

    /// Several loud parts share the headroom, so a full mix stays near the level of a single one.
    static func share(_ sound: OwnSound) -> Float {
        let steady = SIMD4(sound.tone, sound.pad, sound.noise, sound.natureLevel)
        return Float(1 / max(1, (steady * steady).sum() + sound.rhythm * sound.rhythm).squareRoot())
    }

    private static func movement(of nature: OwnSound.Nature, seconds t: Double) -> Double {
        func wave(_ hz: Double) -> Double { 0.5 + 0.5 * sin(2 * .pi * (hz * t).truncatingRemainder(dividingBy: 1)) }
        // The two rates never line up, so the surf does not sound like a clock.
        return switch nature {
        case .ocean: 0.34 + 0.94 * pow(wave(0.115), 2) * (0.44 + 0.56 * wave(0.0439))
        case .forest: 0.55 + 0.62 * wave(0.085) * (0.5 + 0.5 * wave(0.0325))
        case .rain: 0.88 + 0.12 * wave(0.031)
        case .fire: 0.85 + 0.15 * wave(0.21)
        }
    }

    // MARK: - Rendering

    private mutating func steer(_ sound: OwnSound, seconds: Double, speaker: Bool) {
        let share = Self.share(sound)
        let root = Self.padRoot(pitch: sound.pitch)
        // A phone speaker plays little below 200 Hz and makes the beds loud.
        let bedScale: Float = speaker ? 0.35 : 1
        toneTargetHz = speaker && sound.pitch < 200 ? sound.pitch * 2 : sound.pitch
        toneTarget = Float(sound.tone * Self.ease(seconds / 2)) * share * 0.064
        pad.steer(root: speaker ? root * 2 : root,
                  gain: Float(sound.pad * Self.padEntrance(seconds: seconds, hasTone: sound.tone > 0.005)) * share * 0.060,
                  openness: Self.openness(seconds: seconds, sound: sound), seconds: seconds)
        noise.steer(shape: .init(sound.noiseColor), gain: Float(sound.noise) * share * bedScale)
        place.steer(shape: .init(sound.nature), gain: Float(sound.natureLevel) * share * bedScale)
        if place.shape == .init(sound.nature) {
            texture.configure(.init(sound.nature))
            textureTarget = Float(sound.natureLevel) * share * (speaker ? 0.55 : 1)
        } else {
            textureTarget = 0
        }
        movementTarget = Float(Self.movement(of: sound.nature, seconds: seconds))
        beatTarget = Float(sound.rhythm) * share * 1.35
    }

    private mutating func strike(root: Double) {
        let slot = beat % 8
        var rng = XorShift32(seed: UInt32(truncatingIfNeeded: beat) &* 0x9E37_79B9 &+ 131)
        _ = rng.nextUInt32()
        let chance = rng.nextUnit(), pan = 0.36 + 0.28 * rng.nextUnit()
        let note: (ratio: Double, level: Float)? = switch slot {
        case 0: (1, 0.15)
        case 2: (1.5, 0.09)
        case 4: (1, 0.12)
        case 6: (2, 0.08)
        // Now and then a higher note between the steady ones.
        default: chance < 0.22 ? (slot == 3 ? 3 : 4, 0.035) : nil
        }
        guard let note else { return }
        // The voice of four beats ago has faded, so it can start again without a click.
        beats[beat % 4].trigger(frequency: root * note.ratio, level: note.level, pan: pan,
                                decaySeconds: 1.9, sampleRate: Float(rate))
    }

    mutating func sample(_ sound: OwnSound, frame: Int, speaker: Bool) -> (Float, Float) {
        let seconds = Double(frame) / rate
        if untilControl == 0 {
            steer(sound, seconds: seconds, speaker: speaker)
            untilControl = controlInterval
        }
        untilControl -= 1
        if seconds >= Double(beat) * Self.secondsPerBeat {
            strike(root: Self.padRoot(pitch: sound.pitch) * (speaker ? 2 : 1))
            beat += 1
        }

        toneHz += (toneTargetHz - toneHz) * Double(smoothing)
        toneGain += (toneTarget - toneGain) * smoothing
        tonePhase += toneHz / rate
        if tonePhase >= 1 { tonePhase -= 1 }
        let tone = sine(turns: tonePhase) * toneGain

        var (l, r) = pad.sample(rate: rate)
        l += tone
        r += tone

        movement += (movementTarget - movement) * smoothing
        textureGain += (textureTarget - textureGain) * smoothing
        beatGain += (beatTarget - beatGain) * smoothing
        let hiss = noise.sample(), outside = place.sample()
        l += hiss.0 + outside.0 * movement
        r += hiss.1 + outside.1 * movement
        if textureGain > 0.0001 {
            let near = texture.sample(movement: movement)
            l += near.0 * textureGain
            r += near.1 * textureGain
        }
        for i in 0..<beats.count {
            let pulse = beats[i].nextStereo(sampleRate: rate, brightness: 0.25)
            l += pulse.0 * beatGain
            r += pulse.1 * beatGain
        }
        return (l, r)
    }
}

/// Four notes with four partials each. `openness` lets the upper partials in, at the same loudness.
struct OpeningPad {
    private static let ratios: InlineArray<4, Double> = [1, 1.5, 2, 2.5]
    private static let weights: InlineArray<4, Float> = [1, 0.8, 0.62, 0.34]
    private static let pans: InlineArray<4, Float> = [0.42, 0.7, 0.3, 0.58]
    /// Each note breathes at its own slow rate.
    private static let swells: InlineArray<4, Double> = [0.031, 0.043, 0.053, 0.037]
    /// Left and right differ by this much, which moves the sound slowly between them.
    private static let spread = 0.12

    private let smoothing: Float
    private var phases = InlineArray<4, SIMD2<Double>>(repeating: .zero)
    private var hz = SIMD4<Double>(repeating: 0)
    private var hzTarget = SIMD4<Double>(repeating: 0)
    private var left = SIMD4<Float>.zero
    private var leftTarget = SIMD4<Float>.zero
    private var right = SIMD4<Float>.zero
    private var rightTarget = SIMD4<Float>.zero
    private var partials = SIMD4<Float>(1, 0, 0, 0)
    private var partialsTarget = SIMD4<Float>(1, 0, 0, 0)

    init(smoothing: Float) { self.smoothing = smoothing }

    mutating func steer(root: Double, gain: Float, openness: Double, seconds: Double) {
        for i in 0..<4 {
            hzTarget[i] = root * Self.ratios[i]
            let turn = (seconds * Self.swells[i] + Double(i) * 0.27).truncatingRemainder(dividingBy: 1)
            let level = gain * Self.weights[i] * (0.78 + 0.22 * Float(sin(2 * .pi * turn)))
            leftTarget[i] = level * cos(Self.pans[i] * .pi / 2)
            rightTarget[i] = level * sin(Self.pans[i] * .pi / 2)
        }
        if hz[0] == 0 { hz = hzTarget }
        let step = Float(0.05 + 0.75 * openness)
        let next = SIMD4<Float>(1, step, step * step, step * step * step)
        partialsTarget = next / (next * next).sum().squareRoot()
    }

    @inline(__always)
    mutating func sample(rate: Double) -> (Float, Float) {
        hz += (hzTarget - hz) * Double(smoothing)
        left += (leftTarget - left) * smoothing
        right += (rightTarget - right) * smoothing
        partials += (partialsTarget - partials) * smoothing
        let steps = SIMD4<Double>(1, 2, 3, 4)
        var l: Float = 0, r: Float = 0
        for i in 0..<4 {
            var phase = phases[i] + SIMD2(hz[i] - Self.spread, hz[i] + Self.spread) / rate
            phase.replace(with: phase - 1, where: phase .>= 1)
            phases[i] = phase
            let a = steps * phase[0], b = steps * phase[1]
            l += (sine(turns: a - a.rounded(.down)) * partials).sum() * left[i]
            r += (sine(turns: b - b.rounded(.down)) * partials).sum() * right[i]
        }
        return (l, r)
    }
}

/// Two independent noise beds, so the noise surrounds the listener. A new colour fades out and in again:
/// a filter that changes while it sounds can thump.
struct StereoBed {
    struct Shape: Equatable {
        var low: Float
        var high: Float
        var color: NoiseColor
        var gain: Float
    }

    private let rate: Float
    private var left: FilteredNoiseBed
    private var right: FilteredNoiseBed
    private(set) var shape: Shape?
    /// Control steps since the last sound. The filter changes after `fade` of them.
    private var quiet = Self.fade
    private static let fade = 125

    init(seeds: (UInt32, UInt32), rate: Float) {
        self.rate = rate
        left = FilteredNoiseBed(seed: seeds.0, sampleRate: rate)
        right = FilteredNoiseBed(seed: seeds.1, sampleRate: rate)
    }

    mutating func steer(shape next: Shape, gain: Float) {
        if shape != next, quiet >= Self.fade {
            shape = next
            left.configure(lowpassHz: next.high, highpassHz: next.low, color: next.color, sampleRate: rate)
            right.configure(lowpassHz: next.high, highpassHz: next.low, color: next.color, sampleRate: rate)
        }
        let level = shape == next ? gain * next.gain : 0
        quiet = level > 0 ? 0 : min(quiet + 1, Self.fade)
        left.setTargetGain(level)
        right.setTargetGain(level)
    }

    @inline(__always)
    mutating func sample() -> (Float, Float) { (left.nextSample(), right.nextSample()) }
}

extension StereoBed.Shape {
    init(_ color: NoiseSpectrum) {
        self = switch color {
        case .brown: .init(low: 24, high: 300, color: .brown, gain: 0.25)
        case .pink: .init(low: 32, high: 1500, color: .pink, gain: 0.3)
        case .speechMask: .init(low: 180, high: 2200, color: .pink, gain: 0.3)
        }
    }

    init(_ nature: OwnSound.Nature) {
        self = switch nature {
        case .rain: .init(low: 260, high: 2300, color: .pink, gain: 0.3)
        case .ocean: .init(low: 40, high: 1100, color: .pink, gain: 0.4)
        case .forest: .init(low: 180, high: 1500, color: .pink, gain: 0.3)
        case .fire: .init(low: 30, high: 340, color: .brown, gain: 0.2)
        }
    }
}

extension NatureDetail {
    init(_ nature: OwnSound.Nature) {
        self = switch nature {
        case .rain: .glass
        case .ocean: .foam
        case .forest: .leaves
        case .fire: .embers
        }
    }
}
