import CryptoKit
import Foundation

extension FolderReview {
    public struct Cursor: Codable, Equatable, Sendable {
        let inventory: String
        let offset: Int
    }

    public struct Progress: Codable, Equatable, Sendable {
        public var cursor: Cursor?
        public var reviewed: Set<String> = []
        public init() {}
    }

    struct FileStamp: Codable, Equatable {
        let name: String
        let bytes: Int64
        let modified: Int
        let nanoseconds: Int
        let inode: UInt64
        let device: Int32
    }

    struct Batch {
        let range: Range<Int>
        let current: Cursor
        let next: Cursor?
        let restarted: Bool
    }

    /// Whole companion families stay in the same batch; the cursor is valid only for this inventory.
    static func batch(families: [String], inventory: String, resume: Cursor?, limit: Int) -> Batch {
        precondition(limit > 0)
        let offset = resume.flatMap { cursor -> Int? in
            guard cursor.inventory == inventory,
                  cursor.offset == 0 || (families.indices.contains(cursor.offset) && cursor.offset > 0
                    && families[cursor.offset - 1] != families[cursor.offset]) else { return nil }
            return cursor.offset
        } ?? 0
        var end = min(offset + limit, families.count)
        if end > offset, end < families.count, families[end - 1] == families[end] {
            var boundary = end
            while boundary > offset, families[boundary - 1] == families[end] { boundary -= 1 }
            if boundary > offset { end = boundary }
            else { while end < families.count, families[end] == families[offset] { end += 1 } }
        }
        let current = Cursor(inventory: inventory, offset: offset)
        let next = end < families.count ? Cursor(inventory: inventory, offset: end) : nil
        return .init(range: offset..<end, current: current, next: next, restarted: resume != nil && resume != current)
    }

    static func key<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Only local scalar metadata is encoded; nothing contains floating-point or custom encoders.
        return SHA256.hash(data: try! encoder.encode(value)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Contains hashed file identities and cursors only, not paths, previews or source files.
public struct FolderReviewStore: Sendable {
    let directory: URL

    public init(directory: URL) { self.directory = directory }

    public func load(for folder: URL) throws -> FolderReview.Progress {
        do { return try JSONDecoder().decode(FolderReview.Progress.self, from: Data(contentsOf: stateURL(folder))) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return .init()
        }
    }

    public func save(_ progress: FolderReview.Progress, for folder: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(progress).write(to: stateURL(folder), options: .atomic)
    }

    private func stateURL(_ folder: URL) -> URL {
        let key = FolderReview.key(folder.standardizedFileURL.path)
        return directory.appending(path: "\(key).json")
    }
}
