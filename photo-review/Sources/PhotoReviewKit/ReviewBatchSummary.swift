import Foundation

/// What a batch replacement resets, and what it leaves alone. An album is never part of the replacement.
struct ReviewBatchSummary {
    let keepCount: Int
    let undecidedCount: Int
    let discardCount: Int
    let skipCount: Int
    let queuedCount: Int?
    let albumCandidateCount: Int?

    init(session: ReviewSession?, queuedIDs: Set<String>?, albumSelection: PhotoReviewSelection?) {
        let marks = session.map { Array($0.marks.values) } ?? []
        keepCount = marks.count { $0 == .keep }
        undecidedCount = marks.count { $0 == .hold }
        discardCount = marks.count { $0 == .discard }
        skipCount = marks.count { $0 == .skip }
        queuedCount = queuedIDs.map { (session?.page.ids ?? []).count(where: $0.contains) }
        albumCandidateCount = albumSelection.map { $0.keep.count + $0.hold.count + $0.discard.count }
    }

    var message: String {
        let counts: [(Int, ReviewMark)] = [(keepCount, .keep), (undecidedCount, .hold), (discardCount, .discard), (skipCount, .skip)]
        let marks = "Batch marks to replace: " + counts.map { "\($0.0) \($0.1.title)" }.joined(separator: " · ") + "."
        let queue = queuedCount.map { "Review Later stays unchanged (\($0) from this batch)." }
        let albums = albumCandidateCount.flatMap { count in
            count > 0 ? "\(count) items are eligible for album preview. Cancel and choose Preview Albums to review them first." : nil
        }
        return [marks, queue, albums, "Continuing does not create an album or change Photos."].compactMap { $0 }.joined(separator: "\n\n")
    }
}
