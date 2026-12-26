import Foundation

/// The sizes of one storage scan. `storage-report --save` keeps one per day.
struct StorageSnapshot: Codable, Sendable {
    let at: Date
    let capacity: Int64?
    let free: Int64?
    let purgeable: Int64?
    /// Bytes by path.
    let sizes: [String: Int64]
    /// How many places inside a path the scan could not read. A path without gaps is not listed.
    let gaps: [String: Int]
    let configuredPaths: [String]?

    init(_ report: StorageReport, at: Date = .now) {
        self.at = at
        capacity = report.volumeCapacity
        free = report.volumeFree
        purgeable = report.volumePurgeable
        configuredPaths = report.configuredPaths
        sizes = Dictionary(uniqueKeysWithValues: report.items.compactMap { item in item.bytes.map { (item.id, $0) } })
        gaps = Dictionary(uniqueKeysWithValues: report.items.filter { $0.gaps > 0 }.map { ($0.id, $0.gaps) })
    }
}

/// What changed between a saved scan and a newer one.
struct StorageChanges: Codable, Sendable {
    struct Entry: Codable, Identifiable, Sendable {
        let path, name: String
        let bytes: Int64
        var id: String { path }
    }

    let since: Date
    /// Negative when space was used up.
    let free: Int64?
    /// Changes of at least `minimumBytes`, largest first.
    let entries: [Entry]
    /// Includes paths with different scan coverage and anything outside the measured roots.
    let unexplained: Int64?
    var note: String?

    static let minimumBytes: Int64 = 100_000_000

    init(since: Date, free: Int64?, entries: [Entry], unexplained: Int64?) {
        (self.since, self.free, self.entries, self.unexplained) = (since, free, entries, unexplained)
    }

    init(from old: StorageSnapshot, to report: StorageReport) {
        let new = StorageSnapshot(report)
        let names = Dictionary(uniqueKeysWithValues: report.items.map { ($0.id, $0.location.name) })
        since = old.at
        free = new.free.flatMap { now in old.free.map { now - $0 } }
        // A new child row moves bytes out of its parent without moving files on disk.
        guard old.configuredPaths == new.configuredPaths, report.configurationError == nil else {
            entries = []
            unexplained = nil
            note = "Storage locations changed. Only free space is comparable."
            return
        }
        let paths = Set(old.sizes.keys).union(new.sizes.keys)
        let comparable = paths.filter { old.gaps[$0] == new.gaps[$0] }
        if comparable.count != paths.count {
            note = "Excluded \(paths.count - comparable.count) paths with different scan coverage."
        }
        let changes = comparable
            .map { Entry(path: $0, name: names[$0] ?? $0, bytes: (new.sizes[$0] ?? 0) - (old.sizes[$0] ?? 0)) }
        entries = changes.filter { abs($0.bytes) >= Self.minimumBytes }
            .sorted { abs($0.bytes) == abs($1.bytes) ? $0.path < $1.path : abs($0.bytes) > abs($1.bytes) }
        unexplained = free.map { -$0 - changes.map(\.bytes).reduce(0, +) }
    }

    static func format(_ bytes: Int64) -> String {
        (bytes > 0 ? "+" : bytes < 0 ? "−" : "") + StorageReport.format(abs(bytes))
    }
}

/// One JSON line per day in the local state folder.
struct StorageHistory: Sendable {
    static let keptDays = 400
    var file = URL.homeDirectory.appending(path: ".local/state/sjel/storage/history.jsonl")

    /// Oldest first. A damaged line is left out.
    func load() -> [StorageSnapshot] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return ((try? Data(contentsOf: file)) ?? Data()).split(separator: UInt8(ascii: "\n"))
            .compactMap { try? decoder.decode(StorageSnapshot.self, from: $0) }
            .sorted { $0.at < $1.at }
    }

    /// The newest scan from at least `days` calendar days before `now`.
    func baseline(days: Int = 1, before now: Date = .now, calendar: Calendar = .current) -> StorageSnapshot? {
        guard let limit = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now)) else { return nil }
        return load().last { $0.at < limit }
    }

    /// Replaces an earlier scan of the same day.
    func save(_ snapshot: StorageSnapshot, calendar: Calendar = .current) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let kept = load().filter { !calendar.isDate($0.at, inSameDayAs: snapshot.at) } + [snapshot]
        var data = Data()
        for entry in kept.suffix(Self.keptDays) { data += try encoder.encode(entry) + Data("\n".utf8) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
