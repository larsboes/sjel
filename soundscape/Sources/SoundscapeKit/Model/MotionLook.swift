import Foundation

/// What moves behind the player. `original` is the artwork that belongs to the sound.
public enum MotionScene: String, CaseIterable, Codable, Sendable, Identifiable {
    case original, flow, arcs, rings, drift

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .original: "Original"
        case .flow: "Flow"
        case .arcs: "Arcs"
        case .rings: "Rings"
        case .drift: "Drift"
        }
    }

    /// The scene that suits a sound. The picker shows it first after the original.
    package static func fitting(_ mode: SoundscapeMode) -> MotionScene {
        switch mode {
        case .focus, .energize, .transit, .forest: .flow
        case .relax, .ocean, .brownNoise, .sleep, .bedside: .arcs
        case .adaptive, .binaural, .meditate: .rings
        case .study, .cafe, .nightSky, .rain, .fireplace: .drift
        }
    }
}

/// The scene of one sound and the values that all scenes share (0...1).
public struct MotionLook: Codable, Equatable, Sendable {
    public var scene: MotionScene
    public var density: Double
    public var speed: Double
    public var warmth: Double
    /// How much the scene answers to the sound that plays.
    public var reaction: Double

    public init(scene: MotionScene = .original, density: Double = 0.5, speed: Double = 0.4,
                warmth: Double = 0.5, reaction: Double = 0.5) {
        self.scene = scene
        self.density = Self.unit(density, 0.5)
        self.speed = Self.unit(speed, 0.4)
        self.warmth = Self.unit(warmth, 0.5)
        self.reaction = Self.unit(reaction, 0.5)
    }

    /// Every sound starts with its original artwork. The other values already suit the sound.
    package init(for mode: SoundscapeMode) {
        let tone = mode == .adaptive ? SoundscapeMode.focus.defaultParams : mode.defaultParams
        self.init(density: tone.density, speed: tone.motion, warmth: tone.warmth)
    }

    private static func unit(_ value: Double, _ fallback: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : fallback
    }

    private enum CodingKeys: String, CodingKey { case scene, density, speed, warmth, reaction }

    /// A scene of a newer version falls back to the original. A missing value gets its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let standard = MotionLook()
        self.init(
            scene: (try c.decodeIfPresent(String.self, forKey: .scene)).flatMap(MotionScene.init) ?? .original,
            density: try c.decodeIfPresent(Double.self, forKey: .density) ?? standard.density,
            speed: try c.decodeIfPresent(Double.self, forKey: .speed) ?? standard.speed,
            warmth: try c.decodeIfPresent(Double.self, forKey: .warmth) ?? standard.warmth,
            reaction: try c.decodeIfPresent(Double.self, forKey: .reaction) ?? standard.reaction
        )
    }
}
