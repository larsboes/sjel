import Foundation

/// Optional foreground texture. The mode still owns the continuous bed and its slow movement.
package enum NatureDetail: String, Codable, Sendable {
    case glass, foam, leaves, embers

    package var title: String {
        switch self {
        case .glass: "Rain on glass"
        case .foam: "Breaking foam"
        case .leaves: "Rustling leaves"
        case .embers: "Glowing embers"
        }
    }

    package init?(mode: SoundscapeMode) {
        switch mode {
        case .rain: self = .glass
        case .ocean: self = .foam
        case .forest: self = .leaves
        case .fireplace: self = .embers
        default: return nil
        }
    }
}

/// A separate generator keeps added events from changing the chords or weather sequence.
struct NatureVoice {
    private let rate: Float
    private var grains: FilteredNoiseBed
    private var body = CrystalBowlVoice()
    private var rng = XorShift32(seed: 0x7D35_A623)
    private var untilEvent = 0
    private var level: Float = 0
    private var pan: Float = 0.5
    private var decay: Float = 1
    private var detail: NatureDetail?

    init(rate: Float) {
        self.rate = rate
        grains = FilteredNoiseBed(seed: 0xF087_1DA3, sampleRate: rate, color: .white)
        grains.setTargetGain(1)
    }

    mutating func configure(_ next: NatureDetail?) {
        guard detail != next else { return }
        detail = next
        untilEvent = 0
        guard let next else { return }
        let band: (low: Float, high: Float, decay: Float) = switch next {
        case .glass: (760, 2600, 0.019)
        case .foam: (480, 3200, 0.46)
        case .leaves: (1050, 3900, 0.12)
        case .embers: (360, 2400, 0.033)
        }
        grains.configure(lowpassHz: band.high, highpassHz: band.low, sampleRate: rate)
        decay = exp(-1 / (band.decay * rate))
    }

    private mutating func event(_ kind: NatureDetail, movement: Float) {
        let size = rng.nextUnit()
        let interval = rng.nextUnit()
        pan = 0.18 + rng.nextUnit() * 0.64
        switch kind {
        case .glass:
            // Brief impact and pane resonance, without a pitched bubble rising after the tap.
            level = 0.014 + 0.020 * size
            body.trigger(frequency: 610 + 320 * Double(rng.nextUnit()), level: level * 0.18,
                         pan: pan, attackSeconds: 0.005, decaySeconds: 0.052,
                         partialLevel: 0.06, partialDecaySeconds: 0.016, sampleRate: rate)
            untilEvent = Int(rate * (0.12 + interval * interval * 0.97))
        case .foam:
            level = (0.015 + 0.044 * size) * movement * movement
            untilEvent = Int(rate * (0.2 + 0.47 * interval))
        case .leaves:
            level = (0.008 + 0.029 * size) * movement
            untilEvent = Int(rate * (0.08 + 0.67 * interval * interval))
        case .embers:
            level = 0.012 + 0.032 * size
            untilEvent = Int(rate * (0.16 + 1.63 * interval * interval))
        }
    }

    mutating func sample(movement: Float) -> (Float, Float) {
        if untilEvent <= 0, let detail { event(detail, movement: movement) }
        untilEvent -= 1
        let grain = grains.nextSample() * level
        level *= decay
        let (l, r) = body.nextStereo(sampleRate: Double(rate))
        return (l + grain * (1 - pan), r + grain * pan)
    }
}
