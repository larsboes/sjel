import Foundation

extension SoundscapeMode {
    package var supportsCoast: Bool { self == .focus || self == .study }
}

/// A nil opening follows the timer. The window opens towards the middle of the session.
package struct CoastalMix: Codable, Equatable, Sendable {
    package var opening: Double?
    package var surf = 0.7
    package var wind = 0.55
    package var rain = 0.6

    package init(opening: Double? = nil, surf: Double = 0.7, wind: Double = 0.55, rain: Double = 0.6) {
        self.opening = opening
        self.surf = surf
        self.wind = wind
        self.rain = rain
    }

    package func window(progress: Double?) -> Double {
        opening ?? progress.map { 0.5 - 0.5 * cos($0 * 2 * .pi) } ?? 0.5
    }
}

/// Both the renderer and Zen sample this field at the audio cursor, never at wall time.
package struct CoastalWeather: Equatable, Sendable {
    package let wave: Double
    package let gust: Double
    package let glass: Double
    package let opening: Double
    package static let crossing = 1.8

    package init(seconds: Double, opening: Double) {
        func wind(_ t: Double) -> Double {
            0.5 + 0.3 * sin(t * 0.83) + 0.2 * sin(t * 0.23 + sin(t * 0.057))
        }
        self.opening = opening
        gust = wind(seconds)
        glass = wind(seconds - Self.crossing) * (1 - 0.8 * opening)
        wave = 0.5 + 0.5 * sin(seconds * 0.69 + sin(seconds * 0.107))
    }
}

/// Fixed storage. Event indices derive from elapsed audio time so a seek needs no preroll.
struct CoastalScore {
    let rate: Float
    private var wind: FilteredNoiseBed
    private var surf: FilteredNoiseBed
    private var rain: FilteredNoiseBed
    private var drop = CrystalBowlVoice()
    private var voices: InlineArray<2, CrystalBowlVoice> = [.init(), .init()]
    private var nextBeat = 0
    private var nextDrop = 0
    private var beat = 0
    private var dropIndex = 0
    private(set) var noteCount = 0
    private(set) var dropCount = 0
    private var glass: Float = 0
    private let weatherInterval: Int
    private var untilWeather = 0

    init(rate: Float) {
        self.rate = rate
        weatherInterval = max(1, Int(rate / 50))
        wind = FilteredNoiseBed(seed: 71, sampleRate: rate)
        wind.configure(lowpassHz: 460, highpassHz: 110, sampleRate: rate)
        surf = FilteredNoiseBed(seed: 82, sampleRate: rate)
        surf.configure(lowpassHz: 1750, highpassHz: 62, sampleRate: rate)
        rain = FilteredNoiseBed(seed: 93, sampleRate: rate)
        rain.configure(lowpassHz: 3600, highpassHz: 930, sampleRate: rate)
    }

    private func beatFrame(_ index: Int) -> Int {
        Int((Double(index) * Double(rate) * 60 / 72).rounded())
    }

    private func dropFrame(_ index: Int) -> Int {
        let t = Double(index)
        return Int((t + 0.34 * sin(1.7 * t)) * Double(rate))
    }

    mutating func seek(frame: Int) {
        let seconds = Double(frame) / Double(rate)
        beat = Int(seconds * 72 / 60)
        if beatFrame(beat) < frame { beat += 1 }
        nextBeat = beatFrame(beat)
        dropIndex = Int(seconds)
        while dropFrame(dropIndex) < frame { dropIndex += 1 }
        nextDrop = dropFrame(dropIndex)
        untilWeather = 0
        voices = [.init(), .init()]
        drop = .init()
    }

    private mutating func playBeat(mode: SoundscapeMode, progress: Double?, pulse: Float) {
        let phrase = progress.map { $0 < 0.12 || (0.85...0.96).contains($0) } ?? (beat < 64)
        guard (progress ?? 0) < 0.96, pulse > 0 else { return }
        if mode == .study {
            let spacing = phrase ? 16 : 48
            guard beat.isMultiple(of: spacing) else { return }
            let index = beat / spacing
            let pitches: InlineArray<4, Double> = [293.66, 220, 196, 261.63]
            voices[index % 2].bowGlass(frequency: pitches[index % 4], left: index.isMultiple(of: 2),
                                       level: min(0.055, pulse * 0.24), rate: rate)
        } else {
            let slot = beat % 8
            guard phrase ? (slot == 0 || slot == 3) : beat.isMultiple(of: 32) else { return }
            let root = slot == 0
            voices[root ? 0 : 1].trigger(
                frequency: root ? 220 : 329.63, level: min(0.05, pulse * (phrase ? 0.095 : 0.041)),
                pan: root ? 0.39 : 0.61, attackSeconds: 0.028, decaySeconds: 1.08,
                partialLevel: 0.29, partialDecaySeconds: 0.18, sampleRate: rate
            )
        }
        noteCount += 1
    }

    mutating func sample(frame: Int, mode: SoundscapeMode, mix: CoastalMix, progress: Double?,
                         pulse: Float) -> (Float, Float) {
        if untilWeather == 0 {
            let weather = CoastalWeather(seconds: Double(frame) / Double(rate), opening: mix.window(progress: progress))
            wind.setTargetGain(Float(mix.wind * (0.07 + 0.10 * weather.gust) * (0.6 + weather.opening)))
            surf.setTargetGain(Float(mix.surf * (0.04 + 0.10 * weather.wave * weather.wave + 0.04 * weather.gust)
                                     * (0.5 + weather.opening)))
            glass = Float(mix.rain * (1 - 0.8 * weather.opening))
            rain.setTargetGain(Float(mix.rain * (0.045 + 0.06 * weather.glass) * (1 - 0.65 * weather.opening)))
            untilWeather = weatherInterval
        }
        untilWeather -= 1
        if frame >= nextBeat {
            playBeat(mode: mode, progress: progress, pulse: pulse)
            beat += 1
            nextBeat = beatFrame(beat)
        }
        if frame >= nextDrop {
            var rng = XorShift32(seed: UInt32(truncatingIfNeeded: dropIndex) &* 0x9E37_79B9 &+ 71)
            drop.trigger(frequency: 680 + 470 * Double(rng.nextUnit()), level: 0.006 * glass,
                         pan: 0.2 + 0.55 * rng.nextUnit(), attackSeconds: 0.008, decaySeconds: 0.06,
                         partialLevel: 0.12, partialDecaySeconds: 0.018, sampleRate: rate)
            dropIndex += 1
            nextDrop = dropFrame(dropIndex)
            dropCount += 1
        }
        let (dl, dr) = drop.nextStereo(sampleRate: Double(rate))
        let (al, ar) = voices[0].nextStereo(sampleRate: Double(rate))
        let (bl, br) = voices[1].nextStereo(sampleRate: Double(rate))
        let air = wind.nextSample(), sea = surf.nextSample(), pane = rain.nextSample()
        return (al + bl + dl + air + sea * 0.60 + pane, ar + br + dr + air * 0.65 + sea + pane * 0.74)
    }
}

extension CrystalBowlVoice {
    mutating func bowGlass(frequency: Double, left: Bool, level: Float, rate: Float) {
        trigger(frequency: frequency, level: level, pan: left ? 0.4 : 0.6,
                attackSeconds: 2.4, decaySeconds: 4.1, partialLevel: 0.075,
                partialDecaySeconds: 2.6, sampleRate: rate)
    }
}
