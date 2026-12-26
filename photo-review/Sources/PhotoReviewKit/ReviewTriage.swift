import Foundation

struct KeeperHint: Sendable {
    enum Reason: String, Sendable {
        case favorite = "Already a favorite"
        case openEyesAndSmile = "Suggested keeper · open eyes & smile"
        case openEyes = "Suggested keeper · open eyes"
        case faceQuality = "Suggested keeper · sharpest face"
        case appearance = "Suggested keeper · higher Vision score"
    }
    let id: String
    let reason: Reason
}

struct ReviewSection: Identifiable, Sendable {
    let shots: [Shot]
    let title: String
    var note: String?
    var isComparison = false
    var evidence: ShotGroup.Evidence? = nil
    var keeper: KeeperHint?
    var category: ReviewBucket?
    var id: String { shots[0].id }

    /// Only burst and tight-window visual matches allow 1-click "Keep Suggested & Discard Rest".
    /// Other visual matches require manual review.
    var allowsQuickResolve: Bool {
        isComparison && keeper != nil && (evidence == .burst || evidence == .visualSimilarity)
    }
}

/// Computes an atomic mark batch for all unresolved high-confidence comparison groups
/// (bursts / tight visual matches with a clear keeper), skipping Review Later items.
func quickResolveBatch(
    for sections: [ReviewSection],
    existingMarks: [String: ReviewMark],
    queued: Set<String>
) -> (updates: [String: ReviewMark?], groupCount: Int, discardCount: Int) {
    var updates: [String: ReviewMark?] = [:]
    var groupCount = 0
    var discardCount = 0
    for section in sections where section.allowsQuickResolve {
        guard let keeper = section.keeper, !queued.contains(keeper.id) else { continue }
        let hasUnreviewed = section.shots.contains { existingMarks[$0.id] == nil && !queued.contains($0.id) }
        guard hasUnreviewed else { continue }
        updates[keeper.id] = .keep
        var groupDiscards = 0
        for shot in section.shots where shot.id != keeper.id && !queued.contains(shot.id) && existingMarks[shot.id] != .keep {
            updates[shot.id] = .discard
            groupDiscards += 1
        }
        groupCount += 1
        discardCount += groupDiscards
    }
    return (updates, groupCount, discardCount)
}

func triageSections(_ groups: [ShotGroup]) -> [ReviewSection] {
    let comparisons = groups.filter(\.isComparison)
        .sorted { $0.shots.count > $1.shots.count }
        .map { group -> ReviewSection in
            let hint = group.evidence == .videoSimilarity ? nil : keeperHint(for: group.shots)
            var shots = group.shots
            if let hint, let index = shots.firstIndex(where: { $0.id == hint.id }), index > 0 {
                let first = shots.remove(at: index)
                shots.insert(first, at: 0)
            }
            return ReviewSection(shots: shots, title: "Compare \(shots.count) shots", note: group.evidence?.explanation,
                                 isComparison: true, evidence: group.evidence, keeper: hint)
        }

    let singles = groups.lazy.filter { !$0.isComparison }.flatMap(\.shots)
    var buckets: [ReviewBucket: [Shot]] = [:]
    for shot in singles { buckets[ReviewBucket(for: shot), default: []].append(shot) }
    return comparisons + ReviewBucket.allCases.compactMap { bucket in
        guard var shots = buckets[bucket], !shots.isEmpty else { return nil }
        if bucket == .quality {
            shots.sort { effectiveTriageScore(for: $0) < effectiveTriageScore(for: $1) }
        }
        return ReviewSection(shots: shots, title: bucket.title, note: bucket.note, category: bucket)
    }
}

func effectiveTriageScore(for shot: Shot) -> Float {
    let base = shot.signal?.score ?? 0
    return shot.isLensSmudged ? base - Shot.lensSmudgeScorePenalty : base
}

func referenceSection(_ groups: [ShotGroup]) -> ReviewSection? {
    let category = ReviewBucket.reference
    let shots = groups.flatMap(\.shots).filter { ReviewBucket(for: $0) == category }
    guard !shots.isEmpty else { return nil }
    return ReviewSection(shots: shots, title: category.title, note: category.note, category: category)
}

private func keeperHint(for shots: [Shot]) -> KeeperHint? {
    if let favorite = shots.first(where: \.favorite) {
        return shots.count(where: \.favorite) == 1 ? KeeperHint(id: favorite.id, reason: .favorite) : nil
    }
    let portraits = shots.compactMap { shot -> (id: String, signal: ImageSignal, isSmudged: Bool)? in
        guard ReviewBucket(for: shot) != .reference, let signal = shot.signal,
              signal.expressionFaceCount > 0 || signal.faceQuality != nil else { return nil }
        return (shot.id, signal, shot.isLensSmudged)
    }
    let evaluatedPortraits = portraits.filter { $0.signal.expressionFaceCount > 0 }
    if evaluatedPortraits.count >= 2, evaluatedPortraits.count == portraits.count {
        let openEyed = evaluatedPortraits.filter { $0.signal.hasOpenEyes && !$0.isSmudged }
        let blinkingOrSmudged = evaluatedPortraits.filter { $0.signal.closedEyesCount > 0 || $0.isSmudged }
        if openEyed.count == 1, !blinkingOrSmudged.isEmpty, openEyed.count + blinkingOrSmudged.count == evaluatedPortraits.count {
            let winner = openEyed[0]
            return KeeperHint(id: winner.id, reason: winner.signal.smileCount > 0 ? .openEyesAndSmile : .openEyes)
        }
        let smileCandidates = evaluatedPortraits.filter { $0.signal.hasOpenEyes && !$0.isSmudged }
            .sorted {
                if $0.signal.smileCount != $1.signal.smileCount { return $0.signal.smileCount > $1.signal.smileCount }
                return ($0.signal.faceQuality ?? 0) > ($1.signal.faceQuality ?? 0)
            }
        if smileCandidates.count >= 2,
           smileCandidates[0].signal.smileCount > smileCandidates[1].signal.smileCount {
            let bestQ = smileCandidates[0].signal.faceQuality ?? 0.5
            let nextQ = smileCandidates[1].signal.faceQuality ?? 0.5
            if bestQ + 0.12 >= nextQ {
                return KeeperHint(id: smileCandidates[0].id, reason: .openEyesAndSmile)
            }
        }
    }
    let faceSorted = shots.compactMap { shot -> (id: String, quality: Float, isSmudged: Bool)? in
        guard ReviewBucket(for: shot) != .reference,
              let signal = shot.signal, signal.closedEyesCount == 0,
              let q = signal.faceQuality else { return nil }
        let penalized = shot.isLensSmudged ? q - 0.40 : q
        return (shot.id, penalized, shot.isLensSmudged)
    }.sorted { $0.quality > $1.quality }
    if faceSorted.count >= 2, !faceSorted[0].isSmudged,
       faceSorted[0].quality >= 0.35, faceSorted[0].quality - faceSorted[1].quality >= 0.12 {
        return KeeperHint(id: faceSorted[0].id, reason: .faceQuality)
    }
    // Use the score only to compare accessible, non-reference stills of the same moment.
    let sorted = shots.compactMap { shot -> (id: String, score: Float, isSmudged: Bool)? in
        guard ReviewBucket(for: shot) != .reference, shot.signal != nil else { return nil }
        return (shot.id, effectiveTriageScore(for: shot), shot.isLensSmudged)
    }.sorted { $0.score > $1.score }
    guard sorted.count == shots.count, sorted.count >= 2,
          !sorted[0].isSmudged, sorted[0].score >= 0, sorted[0].score - sorted[1].score >= 0.15 else { return nil }
    return KeeperHint(id: sorted[0].id, reason: .appearance)
}

enum ReviewBucket: CaseIterable, Sendable {
    case quality, reference, video, ordinary, unscored

    init(for shot: Shot) {
        if shot.kind == .video { self = .video }
        else if shot.isReferenceCandidate { self = .reference }
        else if !shot.favorite && shot.isLensSmudged { self = .quality }
        else if let signal = shot.signal {
            self = !shot.favorite && signal.score <= -0.30 ? .quality : .ordinary
        } else { self = .unscored }
    }

    var title: String {
        switch self {
        case .quality: "Check image quality"
        case .reference: "Screenshots and possible reference images"
        case .video: "Videos"
        case .ordinary: "Other stills"
        case .unscored: "Not scored"
        }
    }

    var note: String? {
        switch self {
        case .quality: "Vision score 35 or lower, or possible smudged lens. Judge each photo yourself before discarding it."
        case .reference: "Review for usefulness, not how good the image looks."
        case .video: "Sorted by capture date within this batch. Video quality isn't scored from a still."
        case .ordinary: nil
        case .unscored: "The preview or the Vision score wasn't available."
        }
    }
}
