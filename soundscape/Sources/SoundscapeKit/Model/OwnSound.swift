import Foundation

/// The parts of a sound that the owner mixes. It replaces the sound of the mode while it plays.
/// The mode still gives the colour, the timer and the breathing guide.
public struct OwnSound: Codable, Equatable, Sendable {
    /// One place outside, with its own movement and close-up texture.
    public enum Nature: String, CaseIterable, Codable, Sendable, Identifiable {
        case rain, ocean, forest, fire

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .rain: "Rain"
            case .ocean: "Ocean"
            case .forest: "Forest"
            case .fire: "Fire"
            }
        }
    }

    public static let pitchRange = 110.0...440.0
    /// The choices for how long the pad takes to open, in minutes. 0 is open from the start.
    public static let openingChoices = [0, 2, 5, 15]

    /// A pure sustained sine.
    public var tone: Double
    public var pitch: Double
    /// A warm chord on the pitch of the tone.
    public var pad: Double
    /// 1 keeps the pad dark. 0 lets it open completely.
    public var warmth: Double
    /// Minutes until the pad is as bright as `warmth` allows.
    public var opening: Int
    public var noise: Double
    public var noiseColor: NoiseSpectrum
    public var nature: Nature
    public var natureLevel: Double
    public var rhythm: Double
    public var look: MotionLook

    public init(tone: Double = 0.5, pitch: Double = 220, pad: Double = 0.8, warmth: Double = 0.5,
                opening: Int = 5, noise: Double = 0, noiseColor: NoiseSpectrum = .brown,
                nature: Nature = .rain, natureLevel: Double = 0, rhythm: Double = 0,
                look: MotionLook = MotionLook(scene: .rings)) {
        self.tone = Self.unit(tone)
        self.pitch = pitch.isFinite ? min(max(pitch, Self.pitchRange.lowerBound), Self.pitchRange.upperBound) : 220
        self.pad = Self.unit(pad)
        self.warmth = Self.unit(warmth)
        self.opening = min(max(opening, 0), 60)
        self.noise = Self.unit(noise)
        self.noiseColor = noiseColor
        self.nature = nature
        self.natureLevel = Self.unit(natureLevel)
        self.rhythm = Self.unit(rhythm)
        self.look = look
    }

    /// The same sound with each value inside its range. The kernel and the files get only this form.
    package var bounded: OwnSound {
        OwnSound(tone: tone, pitch: pitch, pad: pad, warmth: warmth, opening: opening, noise: noise,
                 noiseColor: noiseColor, nature: nature, natureLevel: natureLevel, rhythm: rhythm, look: look)
    }

    package var isSilent: Bool { max(tone, pad, noise, natureLevel, rhythm) < 0.005 }

    private static func unit(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0 }

    private enum CodingKeys: String, CodingKey {
        case tone, pitch, pad, warmth, opening, noise, noiseColor, nature, natureLevel, rhythm, look
    }

    /// A part that this version does not know stays silent. The other parts still load.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func level(_ key: CodingKeys) throws -> Double { try c.decodeIfPresent(Double.self, forKey: key) ?? 0 }
        let color = try c.decodeIfPresent(String.self, forKey: .noiseColor)
        let place = try c.decodeIfPresent(String.self, forKey: .nature)
        self.init(
            tone: try level(.tone), pitch: try c.decodeIfPresent(Double.self, forKey: .pitch) ?? 220,
            pad: try level(.pad), warmth: try c.decodeIfPresent(Double.self, forKey: .warmth) ?? 0.5,
            opening: try c.decodeIfPresent(Int.self, forKey: .opening) ?? 0,
            noise: color.map { NoiseSpectrum(rawValue: $0) != nil } ?? true ? try level(.noise) : 0,
            noiseColor: color.flatMap(NoiseSpectrum.init) ?? .brown,
            nature: place.flatMap(Nature.init) ?? .rain,
            natureLevel: place.map { Nature(rawValue: $0) != nil } ?? true ? try level(.natureLevel) : 0,
            rhythm: try level(.rhythm),
            look: try c.decodeIfPresent(MotionLook.self, forKey: .look) ?? MotionLook(scene: .rings)
        )
    }
}
