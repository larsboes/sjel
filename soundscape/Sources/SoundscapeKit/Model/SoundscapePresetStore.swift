import Foundation

/// Persists user-created custom soundscape presets to JSON in Application Support.
public struct SoundscapePresetStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = SoundscapeStorage.file("presets.json")
        }
    }

    /// Empty only when there is no file. See `SoundscapeStorage.read`.
    public func load() throws -> [SoundscapeCustomPreset] {
        try SoundscapeStorage.read([SoundscapeCustomPreset].self, from: fileURL) ?? []
    }

    public func save(_ presets: [SoundscapeCustomPreset]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(presets)
        try data.write(to: fileURL, options: .atomic)
    }
}
