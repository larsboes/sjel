import Foundation

/// The running autopilot step, from `~/.local/state/sjel/security/autopilot-progress.json`
/// (`security/autopilot.py`, `Progress`). The file exists only while a run applies changes.
struct AutopilotProgress: Decodable, Equatable, Sendable {
    let pid: Int32
    let started: String
    let stage: String
    let label: String
    let index: Int
    let total: Int
    let stageStarted: String
    /// The last complete run's duration. Nil before the first run with progress.
    let expectedSeconds: Double?

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".local/state/sjel/security/autopilot-progress.json")

    /// Nil when no run is in progress. A file left by a crashed run names a dead process and reads as nil.
    static func load(from url: URL = url, isAlive: (Int32) -> Bool = { kill($0, 0) == 0 }) -> Self? {
        struct Envelope: Decodable { let schemaVersion: Int }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let data = try? Data(contentsOf: url),
              (try? decoder.decode(Envelope.self, from: data))?.schemaVersion == 1,
              let progress = try? decoder.decode(Self.self, from: data), isAlive(progress.pid) else { return nil }
        return progress
    }

    /// Python's `isoformat(timespec="seconds")`: local time, no zone.
    static func date(_ text: String) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return format.date(from: text)
    }

    var startedAt: Date? { Self.date(started) }

    /// Steps finished, as a share of all steps. A step counts once it ends.
    var fractionDone: Double { total > 0 ? Double(index - 1) / Double(total) : 0 }

    /// Seconds left by the last run's duration, or nil without a usable estimate.
    func secondsLeft(now: Date = .now) -> Double? {
        guard let expectedSeconds, let startedAt else { return nil }
        let left = expectedSeconds - now.timeIntervalSince(startedAt)
        return left > 0 ? left : nil
    }
}
