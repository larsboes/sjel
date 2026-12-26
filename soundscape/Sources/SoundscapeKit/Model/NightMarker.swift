import Foundation

/// A running Sjel night or nap, written to the App Group so that install scripts can see it.
/// `mac/Sjel/build.py` and `ios/Sjel/deploy.py` refuse to install while this file is current.
/// Keep the JSON keys in step with `night_marker_blocks` in both scripts.
public struct NightMarker: Codable, Equatable, Sendable {
    /// `SleepSessionKind` raw value: overnight, powerNap, cycleNap or timedNap.
    public var kind: String
    /// windDown, asleep or waking.
    public var phase: String
    public var startedAt: Date
    /// The latest wake time of the plan. Readers treat the marker as stale `staleAfter` later,
    /// so a crashed app cannot block installs for ever.
    public var endsBy: Date
    public var device: String

    public static let staleAfter: TimeInterval = 2 * 3600
    public static let fileName = "night-active.json"
    /// Inside the App Group container. `devicectl device copy from` reads only below `Library/`.
    public static let containerPath = "Library/" + fileName

    public func isCurrent(at now: Date = Date()) -> Bool {
        now < endsBy.addingTimeInterval(Self.staleAfter)
    }
}

public struct NightMarkerStore: Sendable {
    public let fileURL: URL?

    /// Writes nothing and reads nothing.
    public static let disabled = NightMarkerStore(fileURL: URL?.none, useAppGroup: false)

    public init(fileURL: URL? = nil) {
        self.init(fileURL: fileURL, useAppGroup: true)
    }

    private init(fileURL: URL?, useAppGroup: Bool) {
        if fileURL == nil && useAppGroup { SoundscapeStorage.checkNotTesting("NightMarkerStore in the App Group container") }
        self.fileURL = fileURL ?? (!useAppGroup ? nil : FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: SoundscapeSharedStore.appGroupID)?
            .appending(path: NightMarker.containerPath))
    }

    public func load() -> NightMarker? {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(NightMarker.self, from: data)
    }

    /// Writes the marker, or removes it for nil.
    public func save(_ marker: NightMarker?) {
        guard let fileURL else { return }
        guard let marker else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(marker).write(to: fileURL, options: .atomic)
    }

    public static var deviceName: String {
        #if os(macOS)
        "Mac"
        #elseif os(watchOS)
        "Watch"
        #else
        "iPhone"
        #endif
    }
}
