import Foundation

extension MusicPosition {
    var isValid: Bool {
        (0...31_536_000).contains(seconds) && (0...1).contains(nextStep) &&
            (0...Int.max / 2).contains(step) && seed != 0 &&
            [ocean, swell, breeze, drift].allSatisfy { (0...1).contains($0) }
    }
}

/// Only musical state travels. Do not copy route settings, health, profile, location or alarms.
struct SessionTransfer: Codable, Equatable, Sendable {
    static let lifetime: TimeInterval = 60
    let id: UUID
    let capturedAt: Date
    let mode: SoundscapeMode
    let params: SoundscapeParams
    let layers: SoundscapeLayerMix
    let coast: CoastalMix?
    let cursor: MusicPosition
    let heldChord: UInt16?
    let session: SoundscapeSession
    let arrival: Date?
    let volume: Double
    /// Nil from an older version or for a sound of the library.
    var own: OwnSound?
    var ownID: UUID?

    /// A transfer pauses music, not the deadline. Reject malformed or expired positions before
    /// converting seconds to sample indices on the render thread.
    func resumedSession(at now: Date) -> SoundscapeSession? {
        let age = now.timeIntervalSince(capturedAt)
        guard (0...Self.lifetime).contains(age), mode.supportsHold, !session.dawnEnabled,
              !session.isFinished, session.elapsedSeconds >= 0, (0...1).contains(volume),
              cursor.isValid,
              coast == nil || mode.supportsCoast, arrival == nil || mode == .transit else { return nil }
        var levels = [params.warmth, params.motion, params.density, params.space, params.pulse, params.brightness,
                      layers.rain, layers.ocean, layers.fire, layers.wind, layers.brownNoise,
                      layers.thunder, layers.chimes, layers.droplets, layers.harmonics, layers.binauralLevel]
        if let coast { levels += [coast.opening ?? 0, coast.wind, coast.rain, coast.surf] }
        guard levels.allSatisfy({ (0...1).contains($0) }),
              (0...20).contains(layers.binauralHz), (90...360).contains(layers.binauralCarrierHz),
              (1...24).contains(layers.binauralBeatHz), (4...45).contains(layers.amRateHz),
              (0...0.22).contains(layers.amDepth) else { return nil }
        var resumed = session
        if let duration = session.durationSeconds {
            guard duration <= 86_400 else { return nil }
            resumed.elapsedSeconds += age
        }
        return resumed.isFinished ? nil : resumed
    }
}

struct TransitEnvelope {
    /// Lower the bed smoothly over the last ten minutes. An updated ETA only changes the target.
    static func gain(arrival: Date?, now: Date) -> Double {
        guard let arrival else { return 1 }
        let fraction = min(1, max(0, arrival.timeIntervalSince(now) / 600))
        return 0.18 + 0.82 * fraction * fraction * (3 - 2 * fraction)
    }
}

public struct SoundscapeArrival: Identifiable, Sendable {
    public let id: String
    package let title: String
    package let time: Date

    public init(id: String, title: String, time: Date) {
        self.id = id
        self.title = title
        self.time = time
    }
}
