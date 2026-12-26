import Foundation
#if os(iOS)
import CoreHaptics
#endif

/// Single control point on a breathwork haptic envelope curve.
public struct BreathworkHapticSample: Equatable, Sendable {
    public let relativeTime: TimeInterval
    /// Normalized tactile intensity (`0...1`).
    public let intensity: Float
    /// Normalized tactile sharpness (`0...1`).
    public let sharpness: Float

    public init(relativeTime: TimeInterval, intensity: Float, sharpness: Float) {
        self.relativeTime = max(0, relativeTime)
        self.intensity = min(max(intensity, 0), 1)
        self.sharpness = min(max(sharpness, 0), 1)
    }
}

/// Platform-independent breathwork haptic curve descriptor shared between the iOS `CoreHaptics`
/// driver and deterministic cross-platform unit tests.
public struct BreathworkHapticCurve: Equatable, Sendable {
    /// CoreHaptics caps `CHHapticParameterCurve` at 16 control points.
    public static let maxControlPoints = 16

    public let phase: BreathPhase
    public let duration: TimeInterval
    public let samples: [BreathworkHapticSample]
    public let transientPulseTime: TimeInterval?
    public let transientIntensity: Float
    public let transientSharpness: Float

    public var hasTactileOutput: Bool {
        transientPulseTime != nil || samples.contains { $0.intensity > 0.001 }
    }

    public init(
        phase: BreathPhase,
        duration: TimeInterval,
        samples: [BreathworkHapticSample],
        transientPulseTime: TimeInterval? = nil,
        transientIntensity: Float = 0,
        transientSharpness: Float = 0
    ) {
        self.phase = phase
        self.duration = max(0.1, duration)
        self.samples = samples
        self.transientPulseTime = transientPulseTime
        self.transientIntensity = min(max(transientIntensity, 0), 1)
        self.transientSharpness = min(max(transientSharpness, 0), 1)
    }

    /// Generates the gentle tactile ramp/pulse curve for a single breath segment.
    public static func curve(
        for phase: BreathPhase,
        duration: TimeInterval,
        pattern: BreathPattern = .coherent
    ) -> BreathworkHapticCurve {
        let safeDuration = max(0.1, duration)
        switch phase {
        case .inhale:
            let steps = 8
            var points: [BreathworkHapticSample] = []
            points.reserveCapacity(steps + 1)
            for i in 0...steps {
                let u = Double(i) / Double(steps)
                let time = u * safeDuration
                let intensity: Float
                let sharpness: Float
                if pattern == .physiologicalSigh {
                    // Two-stage gentle rise representing the primary inhale + top-off second sip.
                    if u <= 0.625 {
                        let local = u / 0.625
                        let eased = Float(0.5 - 0.5 * cos(local * .pi))
                        intensity = 0.12 + 0.40 * eased
                        sharpness = 0.18 + 0.22 * eased
                    } else if u <= 0.75 {
                        let local = (u - 0.625) / 0.125
                        let dip = Float(sin(local * .pi))
                        intensity = 0.52 - 0.05 * dip
                        sharpness = 0.40 - 0.03 * dip
                    } else {
                        let local = (u - 0.75) / 0.25
                        let eased = Float(0.5 - 0.5 * cos(local * .pi))
                        intensity = 0.52 + 0.16 * eased
                        sharpness = 0.40 + 0.10 * eased
                    }
                } else {
                    let eased = Float(0.5 - 0.5 * cos(u * .pi))
                    intensity = 0.12 + 0.50 * eased
                    sharpness = 0.18 + 0.28 * eased
                }
                points.append(BreathworkHapticSample(relativeTime: time, intensity: intensity, sharpness: sharpness))
            }
            return BreathworkHapticCurve(
                phase: .inhale,
                duration: safeDuration,
                samples: points
            )

        case .holdIn:
            let points: [BreathworkHapticSample] = [
                BreathworkHapticSample(relativeTime: 0, intensity: 0.22, sharpness: 0.24),
                BreathworkHapticSample(relativeTime: safeDuration * 0.5, intensity: 0.20, sharpness: 0.22),
                BreathworkHapticSample(relativeTime: safeDuration, intensity: 0.18, sharpness: 0.20)
            ]
            return BreathworkHapticCurve(
                phase: .holdIn,
                duration: safeDuration,
                samples: points,
                transientPulseTime: min(0.12, safeDuration * 0.1),
                transientIntensity: 0.34,
                transientSharpness: 0.24
            )

        case .exhale:
            let steps = 8
            var points: [BreathworkHapticSample] = []
            points.reserveCapacity(steps + 1)
            for i in 0...steps {
                let u = Double(i) / Double(steps)
                let time = u * safeDuration
                let decay = Float(0.5 + 0.5 * cos(u * .pi))
                let intensity = 0.06 + 0.50 * decay
                let sharpness = 0.12 + 0.26 * decay
                points.append(BreathworkHapticSample(relativeTime: time, intensity: intensity, sharpness: sharpness))
            }
            return BreathworkHapticCurve(
                phase: .exhale,
                duration: safeDuration,
                samples: points
            )

        case .holdOut:
            let points: [BreathworkHapticSample] = [
                BreathworkHapticSample(relativeTime: 0, intensity: 0.0, sharpness: 0.10),
                BreathworkHapticSample(relativeTime: safeDuration, intensity: 0.0, sharpness: 0.10)
            ]
            return BreathworkHapticCurve(
                phase: .holdOut,
                duration: safeDuration,
                samples: points
            )
        }
    }
}

/// Tactile breathwork engine backed by `CHHapticEngine` on iOS and cleanly no-op on macOS/watchOS.
@MainActor
public final class BreathworkHaptics {
    #if os(iOS)
    private var engine: CHHapticEngine?
    private var activePlayer: (any CHHapticPatternPlayer)?
    #endif

    public init() {}

    /// True on hardware that supports CoreHaptics playback (iPhone Taptic Engine).
    public nonisolated static var isSupported: Bool {
        #if os(iOS)
        CHHapticEngine.capabilitiesForHardware().supportsHaptics
        #else
        false
        #endif
    }

    /// Enabled by default on iOS when haptics are supported; off on platforms without CoreHaptics.
    public nonisolated static var defaultEnabled: Bool {
        isSupported
    }

    private var isRunningTests: Bool {
        NSClassFromString("XCTestCase") != nil
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Plays the continuous ramp / soft pulse matching `phase` for `duration` seconds.
    public func playPhase(_ phase: BreathPhase, duration: TimeInterval, pattern: BreathPattern) {
        #if os(iOS)
        guard Self.isSupported, !isRunningTests else { return }
        let curve = BreathworkHapticCurve.curve(for: phase, duration: duration, pattern: pattern)
        stopActivePlayer()
        guard curve.hasTactileOutput else { return }

        do {
            let engine = try ensureEngineStarted()
            var events: [CHHapticEvent] = []
            var parameterCurves: [CHHapticParameterCurve] = []

            if let first = curve.samples.first, curve.samples.contains(where: { $0.intensity > 0.001 }) {
                events.append(
                    CHHapticEvent(
                        eventType: .hapticContinuous,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: first.intensity),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: first.sharpness)
                        ],
                        relativeTime: 0,
                        duration: curve.duration
                    )
                )

                let intensityPoints = curve.samples.map { sample in
                    CHHapticParameterCurve.ControlPoint(relativeTime: sample.relativeTime, value: sample.intensity)
                }
                let sharpnessPoints = curve.samples.map { sample in
                    CHHapticParameterCurve.ControlPoint(relativeTime: sample.relativeTime, value: sample.sharpness)
                }
                parameterCurves.append(
                    CHHapticParameterCurve(
                        parameterID: .hapticIntensityControl,
                        controlPoints: intensityPoints,
                        relativeTime: 0
                    )
                )
                parameterCurves.append(
                    CHHapticParameterCurve(
                        parameterID: .hapticSharpnessControl,
                        controlPoints: sharpnessPoints,
                        relativeTime: 0
                    )
                )
            }

            if let pulseTime = curve.transientPulseTime {
                events.append(
                    CHHapticEvent(
                        eventType: .hapticTransient,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: curve.transientIntensity),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: curve.transientSharpness)
                        ],
                        relativeTime: pulseTime
                    )
                )
            }

            let hapticPattern = try CHHapticPattern(events: events, parameterCurves: parameterCurves)
            let player = try engine.makePlayer(with: hapticPattern)
            activePlayer = player
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // Hardware/simulator interruption or unavailable haptics: fail silently without disrupting audio.
            stopActivePlayer()
        }
        #else
        _ = (phase, duration, pattern)
        #endif
    }

    /// Stops any active tactile breathwork envelope and releases the haptic engine.
    public func stop() {
        #if os(iOS)
        stopActivePlayer()
        engine?.stop()
        engine = nil
        #endif
    }

    #if os(iOS)
    private func stopActivePlayer() {
        try? activePlayer?.stop(atTime: CHHapticTimeImmediate)
        activePlayer = nil
    }

    private func ensureEngineStarted() throws -> CHHapticEngine {
        if let engine {
            try engine.start()
            return engine
        }
        let created = try CHHapticEngine()
        created.playsHapticsOnly = true
        created.isAutoShutdownEnabled = true
        created.resetHandler = { [weak self] in
            Task { @MainActor in
                self?.activePlayer = nil
            }
        }
        try created.start()
        engine = created
        return created
    }
    #endif
}
