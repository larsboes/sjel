import Foundation

/// What moves behind the player. Every sound can have every scene.
public enum MotionScene: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Nothing chosen: the scene that suits the sound. Its saved name is from the time when each sound had one fixed picture.
    case automatic = "original"
    case flow, arcs, rings, drift
    case circles, stars, rain, waves, forest, fire

    /// The scenes to choose from.
    package static let choices = allCases.filter { $0 != .automatic }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .flow: "Flow"
        case .arcs: "Arcs"
        case .rings: "Rings"
        case .drift: "Drift"
        case .circles: "Circles"
        case .stars: "Stars"
        case .rain: "Rain"
        case .waves: "Waves"
        case .forest: "Forest"
        case .fire: "Fire"
        }
    }

    /// These loop and have a density, a speed, a warmth and a reaction. The others only follow the sound.
    package var isAdjustable: Bool {
        switch self {
        case .flow, .arcs, .rings, .drift: true
        case .automatic, .circles, .stars, .rain, .waves, .forest, .fire: false
        }
    }

    /// The scene to draw for a sound.
    package func shown(for mode: SoundscapeMode) -> MotionScene { self == .automatic ? .fitting(mode) : self }

    /// The scene that suits a sound. The picker shows it first.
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

    public init(scene: MotionScene = .automatic, density: Double = 0.5, speed: Double = 0.4,
                warmth: Double = 0.5, reaction: Double = 0.5) {
        self.scene = scene
        self.density = Self.unit(density, 0.5)
        self.speed = Self.unit(speed, 0.4)
        self.warmth = Self.unit(warmth, 0.5)
        self.reaction = Self.unit(reaction, 0.5)
    }

    /// Every sound starts with the scene that suits it, and so do the other values.
    package init(for mode: SoundscapeMode) {
        let tone = mode == .adaptive ? SoundscapeMode.focus.defaultParams : mode.defaultParams
        self.init(density: tone.density, speed: tone.motion, warmth: tone.warmth)
    }

    private static func unit(_ value: Double, _ fallback: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : fallback
    }

    private enum CodingKeys: String, CodingKey { case scene, density, speed, warmth, reaction }

    /// A scene of a newer version falls back to the automatic one. A missing value gets its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let standard = MotionLook()
        self.init(
            scene: (try c.decodeIfPresent(String.self, forKey: .scene)).flatMap(MotionScene.init) ?? .automatic,
            density: try c.decodeIfPresent(Double.self, forKey: .density) ?? standard.density,
            speed: try c.decodeIfPresent(Double.self, forKey: .speed) ?? standard.speed,
            warmth: try c.decodeIfPresent(Double.self, forKey: .warmth) ?? standard.warmth,
            reaction: try c.decodeIfPresent(Double.self, forKey: .reaction) ?? standard.reaction
        )
    }
}
