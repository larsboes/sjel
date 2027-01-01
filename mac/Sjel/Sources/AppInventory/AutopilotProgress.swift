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

    enum CodingKeys: String, CodingKey {
        case schemaVersion, pid, started, stage, label, index, total, stageStarted, expectedSeconds
    }

    init(pid: Int32, started: String, stage: String, label: String, index: Int, total: Int, stageStarted: String, expectedSeconds: Double?) {
        self.pid = pid
        self.started = started
        self.stage = stage
        self.label = label
        self.index = index
        self.total = total
        self.stageStarted = stageStarted
        self.expectedSeconds = expectedSeconds
    }

    init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        guard try box.decode(Int.self, forKey: .schemaVersion) == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: box, debugDescription: "Unsupported schema version")
        }
        pid = try box.decode(Int32.self, forKey: .pid)
        started = try box.decode(String.self, forKey: .started)
        stage = try box.decode(String.self, forKey: .stage)
        label = try box.decode(String.self, forKey: .label)
        index = try box.decode(Int.self, forKey: .index)
        total = try box.decode(Int.self, forKey: .total)
        stageStarted = try box.decode(String.self, forKey: .stageStarted)
        expectedSeconds = try box.decodeIfPresent(Double.self, forKey: .expectedSeconds)
    }

    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".local/state/sjel/security/autopilot-progress.json")

    /// Nil when no run is in progress. A file left by a crashed run names a dead process and reads as nil.
    static func load(from url: URL = url, isAlive: (Int32) -> Bool = { kill($0, 0) == 0 }) -> Self? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let data = try? Data(contentsOf: url),
              let progress = try? decoder.decode(Self.self, from: data), isAlive(progress.pid) else { return nil }
        return progress
    }

    private static let localSecondFormatter: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return format
    }()

    /// Python's `isoformat(timespec="seconds")`: local time, no zone.
    static func date(_ text: String) -> Date? {
        localSecondFormatter.date(from: text)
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
