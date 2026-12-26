#if os(macOS)
import Foundation

/// A one-use continuation for an in-app update, never a general autoplay preference.
struct PlaybackHandoff: Codable {
    static let key = "soundscape.mac.updatePlayback"
    static let lifetime: TimeInterval = 30

    let build: UUID
    let capturedAt: Date
    let output: MacAudioRoute.Output
    let mode: SoundscapeMode
    let volume: Double
    let session: SoundscapeSession
    var heldChord: UInt16?
    var cursor: MusicPosition?
    var arrival: Date?

    func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }

    static func take(from defaults: UserDefaults, build: UUID?, output: MacAudioRoute.Output?,
                     now: Date = Date()) -> Self? {
        guard let data = defaults.data(forKey: key) else { return nil }
        defaults.removeObject(forKey: key)
        guard let saved = try? JSONDecoder().decode(Self.self, from: data),
              saved.build == build, saved.output == output,
              (0...lifetime).contains(now.timeIntervalSince(saved.capturedAt)),
              !saved.session.isFinished, saved.session.elapsedSeconds >= 0,
              !saved.session.dawnEnabled, saved.mode != .bedside else { return nil }
        var session = saved.session
        if session.durationSeconds != nil {
            session.elapsedSeconds += now.timeIntervalSince(saved.capturedAt)
            guard !session.isFinished else { return nil }
        }
        return Self(build: saved.build, capturedAt: saved.capturedAt, output: saved.output,
                    mode: saved.mode, volume: saved.volume, session: session, heldChord: saved.heldChord,
                    cursor: saved.cursor, arrival: saved.arrival)
    }
}
#endif
