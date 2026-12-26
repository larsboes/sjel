import Darwin
import Foundation

/// Cross-device learning progress persisted in `.smiverk-learning.json` at the Obsidian Vault root.
public struct LearningProgressSnapshot: Codable, Equatable, Sendable {
    public var favoriteIDs: Set<String>
    public var masteredIDs: Set<String>
    public var cardReviews: [String: CardReviewState]
    public var updatedAt: Date

    public init(
        favoriteIDs: Set<String> = [],
        masteredIDs: Set<String> = [],
        cardReviews: [String: CardReviewState] = [:],
        updatedAt: Date = Date()
    ) {
        self.favoriteIDs = favoriteIDs
        self.masteredIDs = masteredIDs
        self.cardReviews = cardReviews
        self.updatedAt = updatedAt
    }

    public static let fileName = ".smiverk-learning.json"

    public mutating func apply(_ change: LearningProgressChange) {
        switch change {
        case let .favorite(id, selected):
            if selected { favoriteIDs.insert(id) } else { favoriteIDs.remove(id) }
        case let .mastery(id, selected):
            if selected { masteredIDs.insert(id) } else { masteredIDs.remove(id) }
        case let .review(id, state, reset):
            if let saved = cardReviews[id], saved.lastReviewedAt > state.lastReviewedAt { return }
            cardReviews[id] = state
            if state.box >= 3 { masteredIDs.insert(id) }
            else if reset { masteredIDs.remove(id) }
        case let .remove(ids):
            favoriteIDs.subtract(ids)
            masteredIDs.subtract(ids)
            for id in ids { cardReviews.removeValue(forKey: id) }
        }
    }
}

/// Explicit assignments can be replayed after an interrupted app or widget sync.
public enum LearningProgressChange: Codable, Equatable, Sendable {
    case favorite(String, Bool)
    case mastery(String, Bool)
    case review(String, CardReviewState, reset: Bool)
    case remove(Set<String>)

    public static func rate(_ id: String, from current: CardReviewState?, rating: ReviewCardRating,
                            at date: Date) -> Self {
        .review(id, CardReviewState.updated(from: current, rating: rating, now: date), reset: rating == .again)
    }
}

public protocol LearningProgressCache {
    var progress: LearningProgressSnapshot { get set }
    var pendingProgress: [LearningProgressChange] { get set }
}

public extension LearningProgressCache {
    mutating func record(_ change: LearningProgressChange) {
        progress.apply(change)
        progress.updatedAt = Date()
        pendingProgress.append(change)
    }

    /// Takes the state of the vault. Changes that were recorded after `sent` stay in the queue and in the progress.
    fileprivate mutating func adopt(_ saved: LearningProgressSnapshot?, sent: [LearningProgressChange]) {
        if pendingProgress.starts(with: sent) { pendingProgress.removeFirst(sent.count) }
        guard let saved else { return }
        progress = saved
        for change in pendingProgress { progress.apply(change) }
    }
}

public enum LearningProgressSync {
    /// One exchange at a time, so an older set of changes cannot reach the vault after a newer one.
    private static let turn = NSLock()

    /// Sends the waiting changes to the vault at `root` and takes its state. Call it off the main actor.
    /// iCloud can hold the vault file for seconds. The device cache is locked only in `update`, after that wait,
    /// so a rating or a widget never waits for iCloud.
    @discardableResult
    public static func run<Cache: LearningProgressCache>(
        at root: URL, load: () -> Cache, update: ((inout Cache) throws -> Void) throws -> Cache
    ) throws -> Cache {
        turn.lock()
        defer { turn.unlock() }
        let cache = load(), sent = cache.pendingProgress
        let saved = try exchange(sent, initial: cache.progress, at: root.appendingPathComponent(LearningProgressSnapshot.fileName))
        return try update { $0.adopt(saved, sent: sent) }
    }

    private static func exchange(_ changes: [LearningProgressChange], initial: LearningProgressSnapshot, at url: URL) throws -> LearningProgressSnapshot? {
        // A refresh only reads. A missing vault file leaves pre-sync device caches intact.
        guard !changes.isEmpty else { return try LearningStateFile.read(LearningProgressSnapshot.self, at: url) }
        return try LearningStateFile.update(at: url, initial: initial) { current in
            for change in changes { current.apply(change) }
            current.updatedAt = Date()
        }
    }
}

/// Both the device cache and the vault need a coordinated read-modify-write on Apple platforms.
public enum LearningStateFile {
    public static func read<T: Decodable>(_ type: T.Type, at url: URL) throws -> T? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(type, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    @discardableResult
    public static func update<T: Codable>(at url: URL, initial: T, _ edit: (inout T) throws -> Void) throws -> T {
        func write(_ target: URL) throws -> T {
            var value = try read(T.self, at: target) ?? initial
            try edit(&value)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(value).write(to: target, options: .atomic)
            return value
        }

        let directory = url.deletingLastPathComponent()
        let manager = FileManager.default
        if !manager.isUbiquitousItem(at: url), !manager.isUbiquitousItem(at: directory) {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            // Lock the stable directory inode: atomic replacement changes the file inode.
            let fd = open(directory.path, O_RDONLY | O_DIRECTORY)
            guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            defer { close(fd) }
            guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            return try write(url)
        }

        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { target in
            result = Result { try write(target) }
        }
        if let error = coordinationError { throw error }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }
}
