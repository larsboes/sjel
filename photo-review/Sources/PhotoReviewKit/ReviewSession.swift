import Foundation
import Observation

public enum ReviewBatchSize: Int, CaseIterable, Identifiable, Sendable {
    case focused = 50, quick = 75, full = 200
    public var id: Int { rawValue }
}

/// The order of items across a whole album scope. A nil order in older sessions means newest first.
public enum ReviewOrder: String, CaseIterable, Codable, Identifiable, Sendable {
    case newest, lowestScore
    public var id: Self { self }
    public var title: String {
        switch self {
        case .newest: "Newest first"
        case .lowestScore: "Lowest score first"
        }
    }
}

public enum ReviewMark: String, CaseIterable, Codable, Identifiable, Sendable {
    case keep, hold, discard, skip
    public var id: Self { self }
    public var title: String {
        switch self {
        case .keep: "Keep"
        case .hold: "Undecided"
        case .discard: "Discard?"
        case .skip: "Skip"
        }
    }
}

struct ReviewAssetKey: Sendable {
    let id: String
    let date: Date?
    var time: Date { date ?? .distantPast }
}

public struct ReviewCursor: Codable, Equatable, Sendable {
    let time: Date
    let seenAtBoundary: Set<String>
    var deliveredAhead: Set<String>? = nil
    var pagesDelivered: Int? = nil

    func hasDelivered(_ key: ReviewAssetKey) -> Bool {
        key.time > time || (key.time == time && seenAtBoundary.contains(key.id))
            || deliveredAhead?.contains(key.id) == true
    }
}

public struct ReviewPage: Codable, Equatable, Sendable {
    public let ids: [String]
    public let next: ReviewCursor?
    // Missing in older sessions; nil still means the whole library.
    var albumIDs: [String]? = nil
    // Full-scope position metadata; missing in older sessions.
    var totalCount: Int? = nil
    var offset: Int? = nil
    var batchSize: Int? = nil
    var order: ReviewOrder? = nil
    var pageNumber: Int? = nil
    var pageCount: Int? = nil
    var oversizedGroup: Bool? = nil

    public struct ScopeProgress: Equatable, Sendable {
        public let batchNumber: Int
        public let totalBatches: Int
        public let estimatedBatches: Bool
        public let completedBeforeBatch: Int
        public let batchCount: Int
        public let totalCount: Int

        public func reviewed(inBatch: Int) -> Int {
            min(totalCount, completedBeforeBatch + inBatch)
        }
    }

    public var scopeProgress: ScopeProgress? {
        guard let totalCount, totalCount > 0, let offset, offset >= 0 else { return nil }
        let size = max(1, batchSize ?? ids.count)
        let totalBatches = pageCount ?? max(1, (totalCount + size - 1) / size, (pageNumber ?? 0) + (next == nil ? 0 : 1))
        let batchNumber = pageNumber ?? min(totalBatches, (offset / size) + 1)
        return ScopeProgress(batchNumber: batchNumber, totalBatches: totalBatches, estimatedBatches: pageCount == nil,
                             completedBeforeBatch: min(offset, totalCount),
                             batchCount: ids.count, totalCount: totalCount)
    }
}

public struct ReviewSession: Codable, Equatable, Sendable {
    public let page: ReviewPage
    public var marks: [String: ReviewMark] = [:]
    public var focus: String?
}

func mergedReviewKeys<S: Sequence>(_ keys: S) -> [ReviewAssetKey] where S.Element == ReviewAssetKey {
    var seen: Set<String> = []
    return keys.filter { seen.insert($0.id).inserted }.sorted {
        $0.time == $1.time ? $0.id < $1.id : $0.time > $1.time
    }
}

// Rank each group by its first member in the requested order. Carry only the IDs
// delivered ahead of the boundary, so deleting the leading shot cannot repeat a group.
func reviewPage(count: Int, limit: Int, after: ReviewCursor? = nil, albumIDs: [String]? = nil,
                order: ReviewOrder? = nil, groups: [[String]]? = nil, allGroupsKnown: Bool = true,
                assetAt: (Int) -> ReviewAssetKey) -> ReviewPage {
    precondition(limit > 0)
    let keys = (0..<count).map(assetAt)
    var pending = Set<String>()
    for key in keys {
        if after?.hasDelivered(key) == true { continue }
        pending.insert(key.id)
    }
    let offset = count - pending.count
    var members: [String: [String]] = [:]
    for group in groups ?? [] where group.count > 1 {
        for id in group { members[id] = group }
    }
    var ids: [String] = []
    var boundary: Date?
    var pages = 0, used = 0
    for key in keys where pending.contains(key.id) {
        let group = (members[key.id] ?? [key.id]).filter { pending.remove($0) != nil }
        if used == 0 || used + group.count > limit {
            pages += 1
            if pages > 1 && !allGroupsKnown { break }
            used = 0
        }
        used += group.count
        if pages == 1 {
            ids += group
            boundary = key.time
        }
    }

    let number = (after?.pagesDelivered ?? (offset / limit)) + 1
    var next: ReviewCursor?
    if pages > 1, let boundary {
        var delivered = Set(ids)
        if let after {
            delivered.formUnion(after.seenAtBoundary)
            delivered.formUnion(after.deliveredAhead ?? [])
        }
        var seen = Set<String>(), ahead = Set<String>()
        for key in keys where delivered.contains(key.id) {
            if key.time == boundary { seen.insert(key.id) }
            if key.time < boundary { ahead.insert(key.id) }
        }
        next = ReviewCursor(time: boundary, seenAtBoundary: seen, deliveredAhead: ahead, pagesDelivered: number)
    }
    return ReviewPage(ids: ids, next: next, albumIDs: albumIDs, totalCount: count, offset: offset,
                      batchSize: limit, order: order, pageNumber: number,
                      pageCount: allGroupsKnown || next == nil ? number + max(0, pages - 1) : nil,
                      oversizedGroup: ids.count > limit)
}

public struct ReviewStore {
    let url: URL

    public init(url: URL) { self.url = url }

    public func load() throws -> ReviewSession? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
        let session = try JSONDecoder().decode(ReviewSession.self, from: data)
        let ids = Set(session.page.ids)
        guard !ids.isEmpty, ids.count == session.page.ids.count, ids.count <= ReviewBatchSize.full.rawValue || session.page.oversizedGroup == true,
              session.page.albumIDs.map({ !$0.isEmpty && Set($0).count == $0.count }) ?? true,
              session.marks.keys.allSatisfy(ids.contains), session.focus.map(ids.contains) ?? true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return session
    }

    func save(_ session: ReviewSession) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(session).write(to: url, options: .atomic)
    }
}

@MainActor @Observable final class ReviewProgress {
    private let store: ReviewStore?
    private var restored = false
    private var focusSaveTask: Task<Void, Never>?
    private(set) var session: ReviewSession?
    private(set) var storageMessage: String?
    var persists: Bool { store != nil }

    init(sessionURL: URL?) {
        store = sessionURL.map { ReviewStore(url: $0) }
    }

    func restore() {
        guard !restored else { return }
        restored = true
        do {
            session = try store?.load()
        } catch {
            storageMessage = "Couldn’t load the saved review on this Mac."
        }
    }

    @discardableResult func start(_ page: ReviewPage, focus: String?, undoManager: UndoManager?) -> Bool {
        focusSaveTask?.cancel()
        focusSaveTask = nil
        let replacement = ReviewSession(page: page, focus: focus)
        do {
            try store?.save(replacement)
        } catch {
            storageMessage = "Couldn’t save the new batch. The previous review was kept."
            return false
        }
        undoManager?.removeAllActions(withTarget: self)
        session = replacement
        storageMessage = nil
        return true
    }

    func focus(_ id: String?) {
        guard session?.focus != id else { return }
        session?.focus = id
        scheduleFocusSave()
    }

    func setMark(_ mark: ReviewMark?, id: String, focus: String?, undoManager: UndoManager?) {
        setMarks([id: mark], focus: focus, undoManager: undoManager)
    }

    func setMarks(_ updates: [String: ReviewMark?], focus: String?, undoManager: UndoManager?) {
        guard let active = session else { return }
        let validIDs = Set(active.page.ids)
        var previous: [String: ReviewMark?] = [:]
        var changed = false
        for (id, mark) in updates where validIDs.contains(id) {
            let old = active.marks[id]
            if old != mark {
                previous[id] = old
                changed = true
            }
        }
        guard changed else { self.focus(focus); return }
        let previousFocus = active.focus
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] target in
            MainActor.assumeIsolated {
                target.setMarks(previous, focus: previousFocus, undoManager: undoManager)
            }
        }
        undoManager?.setActionName(previous.count > 1 ? "Batch Photo Marks" : "Photo Mark")
        for (id, mark) in updates where validIDs.contains(id) {
            session?.marks[id] = mark
        }
        session?.focus = focus
        save()
    }

    /// Writes once after the arrow keys rest. Keeps `self`, so closing the window does not lose the position.
    private func scheduleFocusSave() {
        guard store != nil else { return }
        focusSaveTask?.cancel()
        focusSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            save()
        }
    }

    private func save() {
        focusSaveTask?.cancel()
        focusSaveTask = nil
        guard let store, let session else { return }
        do {
            try store.save(session)
            storageMessage = nil
        } catch {
            storageMessage = "Couldn’t save this review on this Mac. Keep the window open until it’s resolved."
        }
    }
}
