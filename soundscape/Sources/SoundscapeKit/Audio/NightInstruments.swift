import Foundation

/// A nearby resonance builds from the actual bowl signal. There is no second strike clock.
struct BowlResonance: Sendable {
    private var x = 0.0
    private var y = 0.0
    private let cosine: Double
    private let sine: Double
    private let drive: Double

    init(frequency: Double, rate: Double) {
        let angle = 2 * Double.pi * frequency / rate
        let decay = exp(-1 / (6.2 * rate))
        cosine = cos(angle) * decay
        sine = sin(angle) * decay
        drive = 2 * (1 - decay)
    }

    mutating func reset() { x = 0; y = 0 }

    mutating func sample(_ input: Float) -> Float {
        let previous = x
        x = cosine * x - sine * y + drive * Double(input)
        y = sine * previous + cosine * y
        return Float(x)
    }
}

/// Only the bowl bus excites these resonators. The alarm, pads and room noise never do.
struct SympatheticBowls {
    private var modes: InlineArray<5, BowlResonance>

    init(rate: Double) {
        let pitches = SoundscapeKernel.crystalBowlPitchesHz
        modes = InlineArray { index in
            let offset = index.isMultiple(of: 2) ? 0.16 : -0.19
            return BowlResonance(frequency: pitches[index] + offset, rate: rate)
        }
    }

    mutating func sample(_ signal: Float) -> Float {
        var response: Float = 0
        for i in 0..<modes.count { response += modes[i].sample(signal) }
        return response * 1.55
    }

    mutating func reset() {
        for i in 0..<modes.count { modes[i].reset() }
    }
}

struct WoodenKnock {
    private var low = CrystalBowlVoice()
    private var high = CrystalBowlVoice()
    private var beat = 0

    mutating func strike(rate: Float) {
        let accent: Float = beat == 0 ? 1 : 0.65
        beat = (beat + 1) % 4
        low.trigger(frequency: 146, level: 0.029 * accent, pan: 0.48,
                    attackSeconds: 0.012, decaySeconds: 0.12, partialLevel: 0.07,
                    partialDecaySeconds: 0.035, sampleRate: rate)
        high.trigger(frequency: 373, level: 0.009 * accent, pan: 0.48,
                     attackSeconds: 0.012, decaySeconds: 0.045, partialLevel: 0.07,
                     partialDecaySeconds: 0.035, sampleRate: rate)
    }

    mutating func sample(rate: Double) -> (Float, Float) {
        let (l, r) = low.nextStereo(sampleRate: rate)
        let (l2, r2) = high.nextStereo(sampleRate: rate)
        return (l + l2, r + r2)
    }
}
