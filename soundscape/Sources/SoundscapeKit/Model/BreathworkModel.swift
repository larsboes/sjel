import Foundation

public enum BreathPhase: String, Equatable, Sendable {
    case inhale = "Inhale"
    case holdIn = "Hold"
    case exhale = "Exhale"
    case holdOut = "Rest"

    public var bellPitchHz: Float {
        switch self {
        case .inhale: 432.0
        case .holdIn: 540.0
        case .exhale: 324.0
        case .holdOut: 288.0
        }
    }
}

public enum BreathPattern: String, CaseIterable, Codable, Identifiable, Sendable {
    case coherent
    case box
    case fourSevenEight
    case physiologicalSigh

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .coherent: "Coherent"
        case .box: "Box 4-4-4-4"
        case .fourSevenEight: "4-7-8"
        case .physiologicalSigh: "Phys. Sigh"
        }
    }

    public var subtitle: String {
        switch self {
        case .coherent: "5.5s in · 5.5s out"
        case .box: "4s in · 4s hold · 4s out · 4s rest"
        case .fourSevenEight: "4s in · 7s hold · 8s out"
        case .physiologicalSigh: "3s double-in · 6s long out"
        }
    }

    public var segments: [(phase: BreathPhase, seconds: Double)] {
        switch self {
        case .coherent:
            [(.inhale, 5.5), (.exhale, 5.5)]
        case .box:
            [(.inhale, 4.0), (.holdIn, 4.0), (.exhale, 4.0), (.holdOut, 4.0)]
        case .fourSevenEight:
            [(.inhale, 4.0), (.holdIn, 7.0), (.exhale, 8.0)]
        case .physiologicalSigh:
            [(.inhale, 3.0), (.exhale, 6.0)]
        }
    }

    public var cycleSeconds: Double {
        segments.reduce(0) { $0 + $1.seconds }
    }

    /// Returns the duration in seconds for `phase` within this breath pattern, or `0` if absent.
    public func duration(for phase: BreathPhase) -> TimeInterval {
        segments.first(where: { $0.phase == phase })?.seconds ?? 0
    }

    /// Evaluates the current breath phase and normalized orb scale (`0...1`) at `elapsed` seconds.
    public func evaluate(at elapsed: TimeInterval) -> BreathFrame {
        let total = max(0.1, cycleSeconds)
        var pos = elapsed.truncatingRemainder(dividingBy: total)
        if pos < 0 { pos += total }

        var cursor = 0.0
        let segs = segments
        for (idx, seg) in segs.enumerated() {
            let end = cursor + seg.seconds
            if pos < end || idx == segs.count - 1 {
                let p = seg.seconds > 0 ? min(max((pos - cursor) / seg.seconds, 0), 1) : 1
                // Smooth sine easing for natural lung expansion/contraction
                let eased = 0.5 - 0.5 * cos(p * .pi)
                let scale: Double = switch seg.phase {
                case .inhale: eased
                case .holdIn: 1.0
                case .exhale: 1.0 - eased
                case .holdOut: 0.0
                }
                return BreathFrame(phase: seg.phase, phaseProgress: p, scale: scale)
            }
            cursor = end
        }
        return BreathFrame(phase: .inhale, phaseProgress: 0, scale: 0)
    }
}

public struct BreathFrame: Equatable, Sendable {
    public let phase: BreathPhase
    public let phaseProgress: Double
    /// 0 (contracted/exhaled) ... 1 (expanded/inhaled).
    public let scale: Double

    public init(phase: BreathPhase, phaseProgress: Double, scale: Double) {
        self.phase = phase
        self.phaseProgress = phaseProgress
        self.scale = scale
    }
}

public struct MeditationSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var pattern: BreathPattern
    /// 0 = off, 5 = every 5 min, 10 = every 10 min.
    public var intervalBellMinutes: Int
    public var phaseCuesEnabled: Bool
    /// Gentle CoreHaptics inhale/hold/exhale guidance (defaults on for supported iOS hardware, no-op on Mac).
    public var hapticsEnabled: Bool

    public init(
        enabled: Bool = false,
        pattern: BreathPattern = .coherent,
        intervalBellMinutes: Int = 5,
        phaseCuesEnabled: Bool = true,
        hapticsEnabled: Bool = BreathworkHaptics.defaultEnabled
    ) {
        self.enabled = enabled
        self.pattern = pattern
        self.intervalBellMinutes = intervalBellMinutes
        self.phaseCuesEnabled = phaseCuesEnabled
        self.hapticsEnabled = hapticsEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, pattern, intervalBellMinutes, phaseCuesEnabled, hapticsEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
            pattern: try c.decodeIfPresent(BreathPattern.self, forKey: .pattern) ?? .coherent,
            intervalBellMinutes: try c.decodeIfPresent(Int.self, forKey: .intervalBellMinutes) ?? 5,
            phaseCuesEnabled: try c.decodeIfPresent(Bool.self, forKey: .phaseCuesEnabled) ?? true,
            hapticsEnabled: try c.decodeIfPresent(Bool.self, forKey: .hapticsEnabled) ?? BreathworkHaptics.defaultEnabled
        )
    }
}
