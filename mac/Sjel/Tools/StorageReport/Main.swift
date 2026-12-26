import Foundation

/// The Storage Review scan from the command line. Same scanner as the app; reads metadata only, deletes nothing.
@main enum StorageReportCLI {
    static let usage = """
    Sjel · Storage report

    storage-report [--json] [--limit N] [--days N] [--save] [--config FILE]

    Measures the same locations as Apps & Security → Storage in Sjel for Mac, largest first.
    --config FILE  Use this location list instead of storage.json. It cannot authorize cleanup.
    --json   Print the full report as JSON (all rows, with guidance and scan gaps).
    --limit  Rows in the text table (default 25; 0 for all).
    --days   Compare with the saved scan from at least N days ago (default 1).
    --save   Save the sizes as today's scan. The schedule local.sjel.storage-history does this every day.
    """

    struct Row: Encodable {
        let name, owner, kind, path, guidance: String
        let bytes: Int64?
        let gaps: Int
        let firstGap: String?
    }

    struct Report: Encodable {
        let volumeCapacity, volumeFree, volumePurgeable: Int64?
        let changes: StorageChanges?
        let measuredBytes: Int64
        let discoveryGaps: [String]
        let items: [Row]
    }

    static func main() {
        var configuration: URL?
        var json = false
        var save = false
        var limit = 25
        var days = 1
        var arguments = CommandLine.arguments.dropFirst()
        while let argument = arguments.popFirst() {
            switch argument {
            case "--config":
                guard let path = arguments.popFirst(), !path.hasPrefix("-") else { fail("--config needs a file path.") }
                configuration = URL(filePath: path)
            case "--json": json = true
            case "--save": save = true
            case "--days":
                guard let value = arguments.popFirst().flatMap(Int.init), value >= 1 else { fail("--days needs a number of 1 or more.") }
                days = value
            case "--limit":
                guard let value = arguments.popFirst().flatMap(Int.init), value >= 0 else { fail("--limit needs a number of 0 or more.") }
                limit = value
            case "-h", "--help": print(usage); return
            default: fail("Unknown argument: \(argument)\n\n\(usage)")
            }
        }

        var report = StorageScanner.scanOnDisk(home: FileManager.default.homeDirectoryForCurrentUser, configuration: configuration)
        if let error = report.configurationError { fail(error) }
        let history = StorageHistory()
        report.changes = history.baseline(days: days).map { StorageChanges(from: $0, to: report) }
        if save {
            do { try history.save(StorageSnapshot(report)) } catch { fail("Could not save the scan: \(error.localizedDescription)") }
        }
        if json { printJSON(report) } else { printTable(report, limit: limit) }
    }

    static func printJSON(_ report: StorageReport) {
        let rows = report.items.map { item in
            Row(name: item.location.name, owner: item.location.owner, kind: item.location.kind.rawValue,
                path: item.location.url.path, guidance: item.location.guidance,
                bytes: item.bytes, gaps: item.gaps, firstGap: item.firstGap)
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try! encoder.encode(Report(
            volumeCapacity: report.volumeCapacity, volumeFree: report.volumeFree, volumePurgeable: report.volumePurgeable, changes: report.changes,
            measuredBytes: report.measuredBytes, discoveryGaps: report.discoveryGaps, items: rows))
        print(String(decoding: data, as: UTF8.self))
    }

    static func printTable(_ report: StorageReport, limit: Int) {
        if let free = report.volumeFree, let capacity = report.volumeCapacity {
            print("Home volume: \(StorageReport.format(free)) free of \(StorageReport.format(capacity))")
        }
        print("\(StorageReport.format(report.measuredBytes)) measured across listed locations. Not an estimate of space you can free.")
        if let purgeable = report.volumePurgeable { print("macOS can free \(StorageReport.format(purgeable)) more by itself.") }
        if let changes = report.changes {
            print("\nSince \(changes.since.formatted(date: .abbreviated, time: .shortened)):")
            if let free = changes.free { print("  \(StorageChanges.format(free))  free space") }
            if let note = changes.note { print("  \(note)") }
            for entry in changes.entries.prefix(10) { print("  \(StorageChanges.format(entry.bytes))  \(entry.path)") }
            if let unexplained = changes.unexplained { print("  \(StorageChanges.format(unexplained))  unattributed change") }
            print("")
        }
        if report.gaps > 0 { print("Partial scan: \(report.gaps) gaps. Use --json to list them.") }
        print("")
        let rows = limit == 0 ? report.items[...] : report.items.prefix(limit)
        for item in rows {
            let size = item.bytes.map(StorageReport.format) ?? "unreadable"
            let padded = size.padding(toLength: max(size.count, 10), withPad: " ", startingAt: 0)
            print("\(padded)  \(item.location.kind.rawValue.padding(toLength: 24, withPad: " ", startingAt: 0))  \(item.location.url.path)")
        }
        if rows.count < report.items.count { print("… \(report.items.count - rows.count) more. Use --limit 0 or --json.") }
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(2)
    }
}
