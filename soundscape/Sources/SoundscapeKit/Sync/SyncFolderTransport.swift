import Foundation

/// Sync files in a folder that iCloud Drive carries between devices: `.sjel-sync/` at the vault
/// root, next to LearningKit's `.smiverk-learning.json`. Obsidian ignores dot folders.
/// Each device writes `<deviceID>.json`. Reads and writes go through NSFileCoordinator.
public struct SyncFolderTransport: SyncTransport {
    public static let folderName = ".sjel-sync"

    /// The vault root, or nil while the app has no vault.
    private let root: @Sendable () -> URL?
    /// Runs the body with access to the root (the iPhone's security-scoped bookmark).
    private let access: @Sendable (URL, (URL) throws -> Void) throws -> Void

    public init(root: @escaping @Sendable () -> URL?,
                access: @escaping @Sendable (URL, (URL) throws -> Void) throws -> Void = { url, body in try body(url) }) {
        self.root = root
        self.access = access
    }

    public struct NoVault: LocalizedError {
        public var errorDescription: String? { "Sync needs the vault folder." }
    }

    public func readAll() throws -> [SyncFile] {
        guard let root = root() else { throw NoVault() }
        var files: [SyncFile] = []
        try access(root) { root in
            let folder = root.appending(path: Self.folderName, directoryHint: .isDirectory)
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            for name in names {
                // iCloud keeps an evicted file as ".<name>.icloud" until it downloads.
                if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                    let real = folder.appending(path: String(name.dropFirst().dropLast(".icloud".count)))
                    try? FileManager.default.startDownloadingUbiquitousItem(at: real)
                    continue
                }
                guard name.hasSuffix(".json") else { continue }
                if let data = Self.coordinatedRead(folder.appending(path: name)),
                   let file = try? decoder.decode(SyncFile.self, from: data) {
                    files.append(file)
                }
            }
        }
        return files
    }

    public func write(_ file: SyncFile) throws {
        guard let root = root() else { throw NoVault() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(file)
        try access(root) { root in
            let folder = root.appending(path: Self.folderName, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.coordinatedWrite(data, to: folder.appending(path: "\(file.deviceID).json"))
        }
    }

    private static func coordinatedRead(_ url: URL) -> Data? {
        var result: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { url in
            result = try? Data(contentsOf: url)
        }
        return result
    }

    private static func coordinatedWrite(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            do { try data.write(to: url, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }
}
