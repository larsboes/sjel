import Foundation

/// Local SoundscapeKit files live in `Application Support/Sjel/Soundscape`.
/// The first access moves files from the pre-rename folder `Application Support/Smiverk/Soundscape`.
public enum SoundscapeStorage {
    public static func directory(applicationSupport: URL? = nil, fileManager: FileManager = .default) -> URL {
        if applicationSupport == nil { checkNotTesting("Application Support/Sjel/Soundscape") }
        let base = applicationSupport
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let current = base.appending(path: "Sjel/Soundscape", directoryHint: .isDirectory)
        let legacy = base.appending(path: "Smiverk/Soundscape", directoryHint: .isDirectory)
        migrateLegacyFiles(from: legacy, to: current, fileManager: fileManager)
        return current
    }

    public static func file(_ name: String) -> URL {
        directory().appending(path: name)
    }

    /// The saved value, or nil if there is no file. Throws when the file exists but cannot be read or decoded.
    /// The caller must then not save over it, because an unreadable file is not an empty one.
    static func read<Value: Decodable>(_ type: Value.Type, from url: URL) throws -> Value? {
        let data: Data
        do { data = try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    /// Stops a `swift test` run that reaches the owner's real state: a default store path, the App Group
    /// container, `UserDefaults.standard`, EventKit or notifications. Tests pass temporary URLs and
    /// UserDefaults instead. Debug builds only. Xcode-hosted app tests run inside the app, so they are not checked.
    static func checkNotTesting(_ what: String) {
        #if DEBUG
        let name = ProcessInfo.processInfo.processName
        if name == "xctest" || name.hasPrefix("swiftpm-testing") {
            preconditionFailure("A test reached real user state: \(what). Pass a temporary URL or UserDefaults.")
        }
        #endif
    }

    /// Moves each legacy file that has no current copy and drops a legacy file identical to its
    /// current copy. A legacy file that differs from its current copy stays in place for review:
    /// it is never written over the current file. Removes the legacy folder, and its parent, once empty.
    @discardableResult
    static func migrateLegacyFiles(from legacy: URL, to destination: URL, fileManager: FileManager = .default) -> [String] {
        guard let names = try? fileManager.contentsOfDirectory(atPath: legacy.path) else { return [] }
        try? fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        var moved: [String] = []
        for name in names.sorted() {
            let source = legacy.appending(path: name)
            let target = destination.appending(path: name)
            if fileManager.fileExists(atPath: target.path) {
                if fileManager.contentsEqual(atPath: source.path, andPath: target.path) {
                    try? fileManager.removeItem(at: source)
                }
            } else if (try? fileManager.moveItem(at: source, to: target)) != nil {
                moved.append(name)
            }
        }
        removeIfEmpty(legacy, fileManager)
        removeIfEmpty(legacy.deletingLastPathComponent(), fileManager)
        return moved
    }

    private static func removeIfEmpty(_ url: URL, _ fileManager: FileManager) {
        guard (try? fileManager.contentsOfDirectory(atPath: url.path))?.isEmpty == true else { return }
        try? fileManager.removeItem(at: url)
    }
}
