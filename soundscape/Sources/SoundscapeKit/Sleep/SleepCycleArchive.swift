import Foundation

/// Imported Sleep Cycle summaries are separate from Sjel's measured alarm history.
package enum SleepCycleArchive {
    package struct Session: Decodable, Identifiable {
        // The export has wall-clock timestamps without offsets. Show them as exported.
        package let start: String
        package let end: String
        package let qualityPercent: Int
        package let regularityPercent: Int
        package let asleepSeconds: Double
        package let inBedSeconds: Double
        package let onsetSeconds: Double
        package let awakeSeconds: Double
        package let dreamSeconds: Double
        package let lightSeconds: Double
        package let deepSeconds: Double
        package let snoreSeconds: Double

        package var id: String { "\(start)/\(end)" }
    }

    /// The archive sits next to the night log, so a controller with a test log never reads the real folder.
    package static func fileURL(beside logStore: NightLogStore) -> URL {
        logStore.fileURL.deletingLastPathComponent().appending(path: "sleep-cycle-history.json")
    }

    package static func load(from url: URL) throws -> [Session] {
        try JSONDecoder().decode([Session].self, from: Data(contentsOf: url))
    }
}
