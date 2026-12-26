import Foundation

/// Deterministic xorshift32 PRNG for lock-free audio-thread noise & organic variation.
struct XorShift32: Sendable {
    private(set) var state: UInt32

    init(seed: UInt32) {
        self.state = seed == 0 ? 0x9E37_79B9 : seed
    }

    @inline(__always)
    mutating func nextUInt32() -> UInt32 {
        var x = state
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        state = x
        return x
    }

    @inline(__always)
    mutating func nextBipolar() -> Float {
        (Float(nextUInt32()) / Float(UInt32.max)) * 2.0 - 1.0
    }

    @inline(__always)
    mutating func nextUnit() -> Float {
        Float(nextUInt32()) / Float(UInt32.max)
    }
}

/// Sine of a phase in turns, for phases in 0..<1. The library `sin` was most of the render cost.
/// The polynomial stays within 3e-7 of it, about 130 dB below full scale.
@inline(__always)
func sine(turns: Double) -> Float {
    sine(turns: SIMD2(repeating: turns))[0]
}

/// The same for several phases at once.
@inline(__always)
func sine(turns: SIMD2<Double>) -> SIMD2<Float> {
    let u = SIMD2<Float>(turns * 2 - 1), s = u * u
    return -u * (1 - s) * (3.1415926 + s * (-2.0261195 + s * (0.52403718 + s * (-0.07519222
        + s * (0.0068679219 - s * 0.00038981590)))))
}

@inline(__always)
func sine(turns: SIMD4<Double>) -> SIMD4<Float> {
    let u = SIMD4<Float>(turns * 2 - 1), s = u * u
    return -u * (1 - s) * (3.1415926 + s * (-2.0261195 + s * (0.52403718 + s * (-0.07519222
        + s * (0.0068679219 - s * 0.00038981590)))))
}

/// `tanh` of both channels: within 2e-7 up to 2, within 1e-4 everywhere, and always inside -1...1.
@inline(__always)
func softClip(_ input: SIMD2<Float>) -> SIMD2<Float> {
    let x = input.clamped(lowerBound: SIMD2(repeating: -4.97), upperBound: SIMD2(repeating: 4.97))
    let s = x * x
    return x * (135135 + s * (17325 + s * (378 + s))) / (135135 + s * (62370 + s * (3150 + s * 28)))
}

/// Spectral color for the real-time noise generator.
enum NoiseColor: Sendable, Equatable {
    case white
    case pink
    case brown
}

/// Colored noise (white / Paul Kellet 1/f pink / 1/f² brown) + two-pole lowpass + DC-blocking highpass,
/// safe for zero-allocation real-time audio.
struct FilteredNoiseBed: Sendable {
    private var rng: XorShift32
    private var color: NoiseColor = .pink
    // Paul Kellet 6-pole (+ white tail) pink noise filter state stored inline (zero heap allocations)
    private var pinkState = InlineArray<7, Float>(repeating: 0)
    // Leaky brown noise integrator state
    private var brownState: Float = 0

    private var lp1: Float = 0
    private var lp2: Float = 0
    private var lpCoeff: Float = 0.05
    private var hpCoeff: Float = 0.995
    private var hpOut: Float = 0
    private var prevLP: Float = 0
    private var currentGain: Float = 0
    private var targetGain: Float = 0
    private var gainStep: Float = 0.0001

    init(seed: UInt32, sampleRate: Float, color: NoiseColor = .pink) {
        self.rng = XorShift32(seed: seed)
        self.color = color
        configure(lowpassHz: 700, highpassHz: 35, color: color, sampleRate: sampleRate)
    }

    mutating func configure(lowpassHz: Float, highpassHz: Float, color: NoiseColor? = nil, sampleRate: Float) {
        if let color {
            self.color = color
        }
        let clampedLP = min(max(lowpassHz, 40), sampleRate * 0.45)
        let clampedHP = min(max(highpassHz, 5), sampleRate * 0.45)
        lpCoeff = 1.0 - exp(-2.0 * .pi * clampedLP / sampleRate)
        hpCoeff = exp(-2.0 * .pi * clampedHP / sampleRate)
        gainStep = 1.0 - exp(-1.0 / (0.25 * sampleRate))
    }

    mutating func setTargetGain(_ gain: Float) {
        targetGain = gain
    }

    @inline(__always)
    mutating func nextSample() -> Float {
        let white = rng.nextBipolar()
        let colored: Float
        switch color {
        case .white:
            colored = white
        case .pink:
            // Paul Kellet economy-plus 1/f filter (-3 dB/oct, ±0.05 dB)
            pinkState[0] = 0.99886 * pinkState[0] + white * 0.0555179
            pinkState[1] = 0.99332 * pinkState[1] + white * 0.0750759
            pinkState[2] = 0.96900 * pinkState[2] + white * 0.1538520
            pinkState[3] = 0.86650 * pinkState[3] + white * 0.3104856
            pinkState[4] = 0.55000 * pinkState[4] + white * 0.5329522
            pinkState[5] = -0.7616 * pinkState[5] - white * 0.0168980
            let pink = (
                pinkState[0] + pinkState[1] + pinkState[2] + pinkState[3]
                + pinkState[4] + pinkState[5] + pinkState[6] + white * 0.5362
            ) * 0.14
            pinkState[6] = white * 0.115926
            colored = pink
        case .brown:
            brownState = (brownState + white * 0.035) * 0.992
            colored = brownState * 2.8
        }

        lp1 += lpCoeff * (colored - lp1)
        lp2 += lpCoeff * (lp1 - lp2)
        hpOut = hpCoeff * (hpOut + lp2 - prevLP)
        prevLP = lp2
        currentGain += gainStep * (targetGain - currentGain)
        return hpOut * currentGain
    }
}

/// Warm harmonic oscillator voice with slow phase drift, subtle stereo detune, and analog-like filter sweep.
struct PadVoice: Sendable {
    /// Left, right, second and third harmonic.
    private var phases = SIMD4<Double>.zero
    /// The slow movement, and a second one that is out of step with it.
    private var slowPhases = SIMD2<Double>.zero
    private var frequency: Double = 110
    private var targetFrequency: Double = 110
    private var gain: Float = 0
    private var targetGain: Float = 0
    private let leftGain: Float
    private let rightGain: Float
    private var lfoRate: Double = 0.08
    private var stereoSpreadHz: Double = 0.18
    private var lpL: Float = 0
    private var lpR: Float = 0

    init(frequency: Double, pan: Float, lfoRate: Double, phaseOffset: Double, stereoSpreadHz: Double = 0.18) {
        self.frequency = frequency
        self.targetFrequency = frequency
        self.leftGain = cos(pan * .pi * 0.5)
        self.rightGain = sin(pan * .pi * 0.5)
        self.lfoRate = lfoRate
        self.phases = [phaseOffset, phaseOffset + 0.13, 0, 0]
        self.stereoSpreadHz = stereoSpreadHz
        self.slowPhases = [phaseOffset, (phaseOffset * 1.618).truncatingRemainder(dividingBy: 1.0)]
    }

    mutating func setTarget(frequency: Double, gain: Float, stereoSpreadHz: Double = 0.18) {
        self.targetFrequency = frequency
        self.targetGain = gain
        self.stereoSpreadHz = stereoSpreadHz
    }

    @inline(__always)
    mutating func nextStereo(sampleRate: Double, brightness: Float, warmth: Float, motion: Float) -> (Float, Float) {
        frequency += (targetFrequency - frequency) * 0.0004
        gain += (targetGain - gain) * 0.00025

        // The incommensurate second rate prevents audible looping over long sessions.
        slowPhases += SIMD2(0.4 + Double(motion) * 1.4, 0.381966 * (0.5 + Double(motion))) * (lfoRate / sampleRate)
        slowPhases.replace(with: slowPhases - 1, where: slowPhases .>= 1)
        let slow = sine(turns: slowPhases)
        let combinedWave = slow[0] * 0.72 + slow[1] * 0.28
        let lfo = 0.65 + 0.35 * combinedWave
        let detune = 1.0 + 0.0022 * Double(combinedWave)

        phases += SIMD4(frequency - stereoSpreadHz * 0.5, frequency + stereoSpreadHz * 0.5,
                        frequency * 2.0 * detune, frequency * 3.0) / sampleRate
        phases.replace(with: phases - 1, where: phases .>= 1)

        let waves = sine(turns: phases)
        let harmonics = waves[2] * (0.06 + brightness * 0.24)
            + waves[3] * (0.015 + brightness * 0.055 * (1.0 - warmth * 0.45))
        let rawL = (waves[0] + harmonics) * gain * lfo
        let rawR = (waves[1] + harmonics) * gain * lfo

        // Gentle moving lowpass shaped by warmth & brightness
        let cutoffCoeff = min(max(0.04 + brightness * 0.24 + (1.0 - warmth) * 0.10 + combinedWave * 0.025, 0.02), 0.55)
        lpL += cutoffCoeff * (rawL - lpL)
        lpR += cutoffCoeff * (rawR - lpR)

        return (lpL * leftGain, lpR * rightGain)
    }
}

/// Gentle plucked overtone / singing-bowl / droplet voice.
struct PulseVoice: Sendable {
    private var phase: Double = 0
    private var overtonePhase: Double = 0
    private var thirdPhase: Double = 0
    private var frequency: Double = 440
    private var envelope: Float = 0
    private var attackGain: Float = 0
    private var attackStep: Float = 0.004
    private var decayCoeff: Float = 0.9995
    private var leftGain: Float = 0.70710678
    private var rightGain: Float = 0.70710678
    private var level: Float = 0

    mutating func trigger(frequency: Double, level: Float, pan: Float, decaySeconds: Float, sampleRate: Float) {
        self.frequency = frequency
        self.level = level
        let clampedPan = min(max(pan, 0.1), 0.9)
        self.leftGain = cos(clampedPan * .pi * 0.5)
        self.rightGain = sin(clampedPan * .pi * 0.5)
        self.envelope = 1.0
        self.attackGain = 0.0
        self.attackStep = 1.0 / max(1.0, 0.008 * sampleRate) // smooth 8ms felt attack
        self.phase = 0
        self.overtonePhase = 0
        self.thirdPhase = 0
        let samples = max(1.0, decaySeconds * sampleRate)
        self.decayCoeff = exp(-4.5 / samples)
    }

    @inline(__always)
    mutating func nextStereo(sampleRate: Double, brightness: Float) -> (Float, Float) {
        guard envelope > 0.0002 else {
            envelope = 0
            return (0, 0)
        }
        if attackGain < 1.0 {
            attackGain = min(1.0, attackGain + attackStep)
        }
        phase += frequency / sampleRate
        if phase >= 1.0 { phase -= 1.0 }
        overtonePhase += (frequency * 2.0) / sampleRate
        if overtonePhase >= 1.0 { overtonePhase -= 1.0 }
        thirdPhase += (frequency * 3.0) / sampleRate
        if thirdPhase >= 1.0 { thirdPhase -= 1.0 }

        let tone = sine(turns: phase)
            + sine(turns: overtonePhase) * (0.12 + 0.22 * brightness)
            + sine(turns: thirdPhase) * (0.04 * brightness)
        let out = tone * envelope * attackGain * level
        envelope *= decayCoeff

        return (out * leftGain, out * rightGain)
    }
}

/// Resonant damped-sine crystal bowl voice: single primary mode plus a subtle shorter-decay
/// second partial, cubic smoothstep attack, and click-free tail handoff on re-strike.
struct CrystalBowlVoice: Sendable {
    private var phase: Double = 0
    private var partialPhase: Double = 0
    private var frequency: Double = 220
    private var envelope: Float = 0
    private var decayCoeff: Float = 0.9999
    private var partialEnvelope: Float = 0
    private var partialDecayCoeff: Float = 0.9995
    private var attackFrames: Int = 1
    private var age: Int = 0
    private var leftGain: Float = 0.70710678
    private var rightGain: Float = 0.70710678
    private var lastOutL: Float = 0
    private var lastOutR: Float = 0
    private var prevTailL: Float = 0
    private var prevTailR: Float = 0
    private var prevTailDecay: Float = 0.995

    var currentEnvelope: Float { envelope }

    mutating func trigger(
        frequency: Double,
        level: Float,
        pan: Float,
        attackSeconds: Float,
        decaySeconds: Float,
        partialLevel: Float,
        partialDecaySeconds: Float,
        sampleRate: Float
    ) {
        // Carry any residual tail out smoothly over ~12 ms so voice reuse never clicks.
        prevTailL = lastOutL
        prevTailR = lastOutR
        prevTailDecay = exp(-1.0 / max(1.0, 0.012 * sampleRate))

        self.frequency = frequency
        self.phase = 0
        self.partialPhase = 0
        self.envelope = level
        self.decayCoeff = exp(-1.0 / max(1.0, decaySeconds * sampleRate))
        self.partialEnvelope = level * partialLevel
        self.partialDecayCoeff = exp(-1.0 / max(1.0, partialDecaySeconds * sampleRate))
        self.attackFrames = max(1, Int(attackSeconds * sampleRate))
        self.age = 0
        let clampedPan = min(max(pan, 0.15), 0.85)
        self.leftGain = cos(clampedPan * .pi * 0.5)
        self.rightGain = sin(clampedPan * .pi * 0.5)
    }

    @inline(__always)
    mutating func nextStereo(sampleRate: Double) -> (Float, Float) {
        var tailL: Float = 0
        var tailR: Float = 0
        if abs(prevTailL) > 1e-6 || abs(prevTailR) > 1e-6 {
            tailL = prevTailL
            tailR = prevTailR
            prevTailL *= prevTailDecay
            prevTailR *= prevTailDecay
        } else {
            prevTailL = 0
            prevTailR = 0
        }

        guard envelope > 1e-5 else {
            envelope = 0
            partialEnvelope = 0
            lastOutL = tailL
            lastOutR = tailR
            return (tailL, tailR)
        }

        let a = min(1.0, Float(age) / Float(attackFrames))
        let attack = a * a * (3.0 - 2.0 * a)
        let primary = sine(turns: phase) * envelope
        let partial: Float
        if partialEnvelope > 1e-5 {
            partial = sine(turns: partialPhase) * partialEnvelope
            partialEnvelope *= partialDecayCoeff
            partialPhase += (frequency * 2.0) / sampleRate
            if partialPhase >= 1.0 { partialPhase -= 1.0 }
        } else {
            partial = 0
            partialEnvelope = 0
        }

        let tone = (primary + partial) * attack
        envelope *= decayCoeff
        age += 1
        phase += frequency / sampleRate
        if phase >= 1.0 { phase -= 1.0 }

        let outL = tone * leftGain + tailL
        let outR = tone * rightGain + tailR
        lastOutL = outL
        lastOutR = outR
        return (outL, outR)
    }
}

/// Diffuse stereo room: four input allpass diffusers per side feed an eight-line feedback delay
/// network with a Hadamard mix and damped feedback. `space` sets the tail length and the wet level.
/// All buffers are allocated in `init`; `process` does not allocate.
struct StereoSpaceFX: Sendable {
    static let lineCount = 8
    /// Prime-ish lengths in milliseconds so no two lines share a period.
    private static let lineMilliseconds: [Float] = [31.7, 37.9, 43.3, 51.1, 57.7, 64.9, 71.3, 79.1]
    /// Per side: four short allpasses blur transients before they reach the network.
    /// Left uses the first four, right the last four.
    private static let diffuserMilliseconds: [Float] = [3.1, 4.7, 7.9, 11.3, 3.7, 5.9, 8.9, 13.1]
    private static let diffuserGain: Float = 0.62
    /// Below this the tail is the same on both sides, as in a real room. Wide bass
    /// cancels when an iPhone speaker or a mono output sums the two channels.
    static let monoBelowHz: Float = 220
    /// The send to the room drops the bass. A long tail would pile up low end and muddy the bed.
    static let sendAboveHz: Float = 150

    private var buffer: [Float]
    private var offsets = InlineArray<8, Int>(repeating: 0)
    private var lengths = InlineArray<8, Int>(repeating: 1)
    private var cursors = InlineArray<8, Int>(repeating: 0)
    private var feedback = SIMD8<Float>.zero
    private var damp = SIMD8<Float>.zero
    private var diffuser: [Float]
    private var diffuserOffsets = InlineArray<8, Int>(repeating: 0)
    private var diffuserLengths = InlineArray<8, Int>(repeating: 1)
    private var diffuserCursors = InlineArray<8, Int>(repeating: 0)
    private let sampleRate: Float
    private let dampCoeff: Float
    private let bassCoeff: Float
    private var sideBass: Float = 0
    private let sendCoeff: Float
    private var sendBassL: Float = 0
    private var sendBassR: Float = 0
    private var configuredSpace: Float = -1
    private var wet: Float = 0

    init(sampleRate: Float) {
        self.sampleRate = sampleRate
        // Air and soft walls: the tail loses highs above about 4 kHz on every pass.
        dampCoeff = 1 - exp(-2 * .pi * min(4200, sampleRate * 0.45) / sampleRate)
        bassCoeff = 1 - exp(-2 * .pi * Self.monoBelowHz / sampleRate)
        sendCoeff = 1 - exp(-2 * .pi * Self.sendAboveHz / sampleRate)
        var total = 0
        for i in 0..<Self.lineCount {
            let length = max(16, Int(Self.lineMilliseconds[i] * 0.001 * sampleRate))
            offsets[i] = total
            lengths[i] = length
            total += length
        }
        buffer = [Float](repeating: 0, count: total)
        var diffuserTotal = 0
        for i in 0..<Self.diffuserMilliseconds.count {
            let length = max(8, Int(Self.diffuserMilliseconds[i] * 0.001 * sampleRate))
            diffuserOffsets[i] = diffuserTotal
            diffuserLengths[i] = length
            diffuserTotal += length
        }
        diffuser = [Float](repeating: 0, count: diffuserTotal)
    }

    /// Reverberation time in seconds for a `space` value.
    static func decaySeconds(space: Float) -> Float { 0.9 + 2.2 * min(max(space, 0), 1) }

    private mutating func configure(space: Float) {
        configuredSpace = space
        let rt60 = Self.decaySeconds(space: space)
        for i in 0..<Self.lineCount {
            // -60 dB after rt60 seconds, spread over this line's round trips.
            feedback[i] = pow(10, -3 * Float(lengths[i]) / (rt60 * sampleRate))
        }
        wet = 0.18 + space * 0.42
    }

    /// Runs each side through its four allpasses. One buffer access for all eight keeps
    /// Swift's ownership check out of the inner loop.
    @inline(__always)
    private mutating func diffuse(_ input: SIMD2<Float>) -> SIMD2<Float> {
        var signal = input
        diffuser.withUnsafeMutableBufferPointer { line in
            for stage in 0..<4 {
                let left = diffuserOffsets[stage] + diffuserCursors[stage]
                let right = diffuserOffsets[stage + 4] + diffuserCursors[stage + 4]
                let delayed = SIMD2(line[left], line[right])
                let stored = signal + delayed * Self.diffuserGain
                line[left] = stored[0]
                line[right] = stored[1]
                signal = delayed - stored * Self.diffuserGain
            }
        }
        for i in 0..<Self.lineCount {
            let next = diffuserCursors[i] + 1
            diffuserCursors[i] = next >= diffuserLengths[i] ? 0 : next
        }
        return signal
    }

    @inline(__always)
    mutating func process(left: Float, right: Float, space: Float) -> (Float, Float) {
        if space != configuredSpace { configure(space: space) }

        sendBassL += sendCoeff * (left - sendBassL)
        sendBassR += sendCoeff * (right - sendBassR)
        let send = diffuse(SIMD2(left - sendBassL, right - sendBassR))

        var taps = SIMD8<Float>.zero
        for i in 0..<Self.lineCount { taps[i] = buffer[offsets[i] + cursors[i]] }
        damp += dampCoeff * (taps - damp)
        taps = damp

        // Left and right read alternate lines, so the two sides stay decorrelated above the bass.
        let rawL = taps.evenHalf.sum() * 0.5
        let rawR = taps.oddHalf.sum() * 0.5
        let mid = (rawL + rawR) * 0.70710678
        let side = (rawL - rawR) * 0.70710678
        sideBass += bassCoeff * (side - sideBass)
        let tailL = mid + (side - sideBass)
        let tailR = mid - (side - sideBass)

        // Fast Walsh-Hadamard transform: a lossless mix of all eight lines.
        for _ in 0..<3 {
            taps = SIMD8(lowHalf: taps.evenHalf + taps.oddHalf, highHalf: taps.evenHalf - taps.oddHalf)
        }
        let norm: Float = 0.35355339 // 1 / sqrt(8)
        var input = SIMD8<Float>(repeating: send[0])
        input.oddHalf = SIMD4(repeating: send[1])
        let stored = input * 0.5 + taps * norm * feedback

        buffer.withUnsafeMutableBufferPointer { line in
            for i in 0..<Self.lineCount { line[offsets[i] + cursors[i]] = stored[i] }
        }
        for i in 0..<Self.lineCount {
            let next = cursors[i] + 1
            cursors[i] = next >= lengths[i] ? 0 : next
        }

        let dry = 1 - wet * 0.35
        return (left * dry + tailL * wet, right * dry + tailR * wet)
    }
}
