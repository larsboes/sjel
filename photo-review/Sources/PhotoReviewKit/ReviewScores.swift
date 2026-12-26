import Foundation
import Vision

enum VisionRequests {
    @TaskLocal static var onPerform: (@Sendable () -> Void)?

    static func perform<T: Sendable>(_ operation: () async throws -> T) async -> T? {
        onPerform?()
        return try? await operation()
    }
}

struct ReviewInput: Sendable {
    let shot: Shot
    let modified: Date?
}

struct AnalyzedShot: Sendable {
    let shot: Shot
    let fingerprint: MediaFingerprint?
    var print: FeaturePrintObservation? { fingerprint?.frames.first?.feature }
}

struct ReviewFeatures: Codable, Sendable {
    let fingerprint: MediaFingerprint?
    var print: FeaturePrintObservation? { fingerprint?.frames.first?.feature }
    let signal: ImageSignal?
    let lensSmudgeScore: Float?
}

/// One atomic record per asset. Replacing an edit does not rewrite the library.
struct ReviewFeatureCache: Sendable {
    static let version = 2
    let directory: URL
    let version: Int

    private struct Record: Codable {
        let version: Int
        let modified: Date?
        let features: ReviewFeatures
    }

    init(directory: URL, version: Int = Self.version) {
        self.directory = directory
        self.version = version
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
    }

    private func url(_ input: ReviewInput) -> URL {
        directory.appending(path: FolderReview.key(input.shot.id))
    }

    func read(_ input: ReviewInput) -> ReviewFeatures? {
        guard let data = try? Data(contentsOf: url(input)),
              let record = try? PropertyListDecoder().decode(Record.self, from: data),
              record.version == version, record.modified == input.modified else { return nil }
        return record.features
    }

    func save(_ features: ReviewFeatures, for input: ReviewInput) {
        guard !Task.isCancelled, features.fingerprint != nil, input.shot.kind == .video || features.signal != nil else { return }
        let record = Record(version: version, modified: input.modified, features: features)
        try? PropertyListEncoder().encode(record).write(to: url(input), options: .atomic)
    }
}

func analyzeReview(_ inputs: [ReviewInput], cache: ReviewFeatureCache,
                   preview: @escaping @Sendable (ReviewInput) -> CGImage?,
                   video: @escaping @Sendable (ReviewInput) async -> MediaFingerprint? = { _ in nil },
                   report: @MainActor @Sendable (Int, Int) -> Void) async -> [AnalyzedShot] {
    var results = [AnalyzedShot?](repeating: nil, count: inputs.count)
    await report(0, inputs.count)
    await withTaskGroup(of: (Int, AnalyzedShot).self) { group in
        func submit(_ index: Int) {
            let input = inputs[index]
            group.addTask {
                var shot = input.shot
                var features = cache.read(input)
                if features == nil, !Task.isCancelled {
                    if shot.kind == .video {
                        if let fingerprint = await video(input) {
                            features = ReviewFeatures(fingerprint: fingerprint, signal: nil, lensSmudgeScore: nil)
                        }
                    } else if let image = preview(input) {
                        features = await inspectPhoto(image)
                    }
                    if let features { cache.save(features, for: input) }
                }
                shot.signal = features?.signal
                shot.lensSmudgeScore = features?.lensSmudgeScore
                return (index, AnalyzedShot(shot: shot, fingerprint: features?.fingerprint))
            }
        }
        let workers = min(4, inputs.count)
        for index in 0..<workers { submit(index) }
        var completed = 0
        for await (index, result) in group {
            if Task.isCancelled { group.cancelAll(); break }
            results[index] = result
            if completed + workers < inputs.count { submit(completed + workers) }
            completed += 1
            if completed.isMultiple(of: 6) || completed == inputs.count {
                await report(completed, inputs.count)
            }
        }
    }
    return results.compactMap { $0 }
}

/// Reuses the date-descending page machinery: a lower score becomes a later "time", so it sorts first.
/// Smudged stills receive `Shot.lensSmudgeScorePenalty` so they surface earlier in quality triage.
/// Unscored items (videos, missing previews) keep no position and come last.
func scoreOrderedKeys(
    _ keys: [ReviewAssetKey],
    scores: [String: Float],
    lensSmudgeScores: [String: Float] = [:]
) -> [ReviewAssetKey] {
    mergedReviewKeys(keys.map { key in
        let effective: Float? = scores[key.id].map { raw in
            let smudge = lensSmudgeScores[key.id] ?? 0
            return smudge >= Shot.lensSmudgeThreshold ? raw - Shot.lensSmudgeScorePenalty : raw
        }
        return ReviewAssetKey(id: key.id, date: effective.map { Date(timeIntervalSinceReferenceDate: -Double($0)) })
    })
}

func rankedKeys(_ shots: [Shot], order: ReviewOrder) -> [ReviewAssetKey] {
    let keys = shots.map { ReviewAssetKey(id: $0.id, date: $0.date) }
    guard order == .lowestScore else { return mergedReviewKeys(keys) }
    var scores: [String: Float] = [:], smudges: [String: Float] = [:]
    for shot in shots {
        scores[shot.id] = shot.signal?.score
        smudges[shot.id] = shot.lensSmudgeScore
    }
    return scoreOrderedKeys(keys, scores: scores, lensSmudgeScores: smudges)
}
