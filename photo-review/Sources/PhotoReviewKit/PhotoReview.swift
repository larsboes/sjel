import AppKit
import AVFoundation
import CoreImage
import Photos
import SwiftUI
import Synchronization
import Vision

public struct Shot: Identifiable, Sendable {
    public static let lensSmudgeThreshold: Float = 0.75
    public static let lensSmudgeScorePenalty: Float = 0.50

    public enum Kind: String, Codable, Sendable { case photo = "Photo", live = "Live Photo", screenshot = "Screenshot", video = "Video" }
    public let id: String
    public let date: Date?
    public let kind: Kind
    let favorite: Bool
    let burst: String?
    let width: Int
    let height: Int
    public internal(set) var preview: CGImage?
    var duration: TimeInterval?
    public var signal: ImageSignal?
    public var lensSmudgeScore: Float? = nil

    public var isLensSmudged: Bool { (lensSmudgeScore ?? 0) >= Self.lensSmudgeThreshold }
    public var isReferenceCandidate: Bool {
        kind == .screenshot || signal?.isUtility == true || signal?.hasText == true
    }
}

extension Shot: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, date, kind, favorite, burst, width, height, duration, signal, lensSmudgeScore
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let date = try container.decodeIfPresent(Date.self, forKey: .date)
        let kind = try container.decode(Kind.self, forKey: .kind)
        let favorite = try container.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        let burst = try container.decodeIfPresent(String.self, forKey: .burst)
        let width = try container.decode(Int.self, forKey: .width)
        let height = try container.decode(Int.self, forKey: .height)
        let duration = try container.decodeIfPresent(TimeInterval.self, forKey: .duration)
        let signal = try container.decodeIfPresent(ImageSignal.self, forKey: .signal)
        let lensSmudgeScore = try container.decodeIfPresent(Float.self, forKey: .lensSmudgeScore)
        self.init(
            id: id,
            date: date,
            kind: kind,
            favorite: favorite,
            burst: burst,
            width: width,
            height: height,
            preview: nil,
            duration: duration,
            signal: signal,
            lensSmudgeScore: lensSmudgeScore
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(date, forKey: .date)
        try container.encode(kind, forKey: .kind)
        try container.encode(favorite, forKey: .favorite)
        try container.encodeIfPresent(burst, forKey: .burst)
        try container.encode(width, forKey: .width)
        try container.encode(height, forKey: .height)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encodeIfPresent(signal, forKey: .signal)
        try container.encodeIfPresent(lensSmudgeScore, forKey: .lensSmudgeScore)
    }
}

struct ShotGroup: Identifiable, Sendable {
    enum Evidence: Sendable {
        case burst, visualSimilarity, sameDaySimilarity, screenshotSimilarity, videoSimilarity

        var explanation: String {
            switch self {
            case .burst: "From the same Photos burst."
            case .visualSimilarity: "Close in capture time and visually similar. Not necessarily duplicates."
            case .sameDaySimilarity: "Taken the same day and visually similar. Not necessarily duplicates."
            case .screenshotSimilarity: "Similar screenshots. Check each item before marking it."
            case .videoSimilarity: "Similar sampled video frames. Check playback and audio separately."
            }
        }
    }

    let shots: [Shot]
    let isComparison: Bool
    var evidence: Evidence? = nil
    var id: String { shots[0].id }
    var title: String { isComparison ? "Compare these shots" : "Individual items" }
}

func reviewSections(_ groups: [ShotGroup]) -> [ShotGroup] {
    var sections: [ShotGroup] = []
    var singles: [Shot] = []
    for group in groups {
        if group.isComparison {
            if !singles.isEmpty { sections.append(ShotGroup(shots: singles, isComparison: false)) }
            singles.removeAll()
            sections.append(group)
        } else {
            singles.append(contentsOf: group.shots)
        }
    }
    if !singles.isEmpty { sections.append(ShotGroup(shots: singles, isComparison: false)) }
    return sections
}

enum SimilarityScope {
    case library
    case album(Calendar = .current)

    enum Window {
        case immediate, nearby, sameDay

        var threshold: Float {
            switch self {
            case .immediate: 0.75
            case .nearby: 0.5
            case .sameDay: 0.42
            }
        }
    }

    func window(from anchor: Date?, to date: Date?) -> Window? {
        guard let anchor, let date else { return nil }
        let seconds = abs(date.timeIntervalSince(anchor))
        if seconds <= 4 { return .immediate }
        if seconds <= 120 { return .nearby }
        if case .album(let calendar) = self, calendar.isDate(anchor, inSameDayAs: date) { return .sameDay }
        return nil
    }
}

private extension Shot.Kind {
    var isScene: Bool { self == .photo || self == .live }
}

private func confirmedBursts(_ shots: [Shot]) -> [String: [Int]] {
    var bursts: [String: [Int]] = [:]
    for (index, shot) in shots.enumerated() where shot.kind.isScene {
        if let burst = shot.burst { bursts[burst, default: []].append(index) }
    }
    return bursts.filter { $0.value.count > 1 }
}

/// Inputs are chronological. Compare against each group's first shot, never its latest match.
func groupShots(_ items: [AnalyzedShot], scope: SimilarityScope = .library,
                distance: ((Int, Int) -> Float?)? = nil) -> [ShotGroup] {
    let distance = distance ?? { featureDistance(items[$0].print, items[$1].print) }
    let confirmed = confirmedBursts(items.map(\.shot)).values
    let reserved = Set(confirmed.flatMap { $0 })
    var groups: [(indices: [Int], evidence: ShotGroup.Evidence)] = []
    var firstOpen = 0
    for (index, item) in items.enumerated() where !reserved.contains(index) {
        if Task.isCancelled { break }
        let shot = item.shot
        var match: Int?
        for candidate in firstOpen..<groups.count {
            let first = groups[candidate].indices[0]
            let anchor = items[first]
            guard let window = scope.window(from: anchor.shot.date, to: shot.date) else {
                if candidate == firstOpen { firstOpen += 1 }
                continue
            }
            if shot.kind.isScene && anchor.shot.kind.isScene {
                guard let score = distance(index, first), score <= window.threshold else { continue }
                if window == .sameDay { groups[candidate].evidence = .sameDaySimilarity }
            } else {
                guard shot.kind == anchor.shot.kind, let fingerprint = item.fingerprint,
                      anchor.fingerprint?.evidence(comparedTo: fingerprint) != nil else { continue }
            }
            match = candidate
            break
        }
        if let match {
            groups[match].indices.append(index)
        } else {
            let evidence: ShotGroup.Evidence = switch shot.kind {
            case .photo, .live: .visualSimilarity
            case .screenshot: .screenshotSimilarity
            case .video: .videoSimilarity
            }
            groups.append(([index], evidence))
        }
    }
    groups += confirmed.map { ($0, .burst) }
    return groups.sorted { $0.indices[0] < $1.indices[0] }.map { indices, evidence in
        let comparison = indices.count > 1
        return ShotGroup(shots: indices.map { items[$0].shot }, isComparison: comparison,
                         evidence: comparison ? evidence : nil)
    }
}

public struct ImageSignal: Sendable {
    let score: Float
    let isUtility: Bool
    var faceQuality: Float? = nil
    public var hasText: Bool = false
    /// Faces actually evaluated by CoreImage's blink/smile detector (0 means expression is unknown).
    var expressionFaceCount: Int = 0
    var closedEyesCount: Int = 0
    var smileCount: Int = 0
    /// Normalized Vision bounding box (origin bottom-left) of the primary detected face, when any.
    var primaryFaceRect: CGRect? = nil

    var hasOpenEyes: Bool { expressionFaceCount > 0 && closedEyesCount == 0 }
}

extension ImageSignal: Codable {
    private enum CodingKeys: String, CodingKey {
        case score, isUtility, faceQuality, hasText, expressionFaceCount, closedEyesCount, smileCount, primaryFaceRect
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let score = try container.decode(Float.self, forKey: .score)
        let isUtility = try container.decodeIfPresent(Bool.self, forKey: .isUtility) ?? false
        let faceQuality = try container.decodeIfPresent(Float.self, forKey: .faceQuality)
        let hasText = try container.decodeIfPresent(Bool.self, forKey: .hasText) ?? false
        let expressionFaceCount = try container.decodeIfPresent(Int.self, forKey: .expressionFaceCount) ?? 0
        let closedEyesCount = try container.decodeIfPresent(Int.self, forKey: .closedEyesCount) ?? 0
        let smileCount = try container.decodeIfPresent(Int.self, forKey: .smileCount) ?? 0
        let primaryFaceRect = try container.decodeIfPresent(CGRect.self, forKey: .primaryFaceRect)
        self.init(
            score: score,
            isUtility: isUtility,
            faceQuality: faceQuality,
            hasText: hasText,
            expressionFaceCount: expressionFaceCount,
            closedEyesCount: closedEyesCount,
            smileCount: smileCount,
            primaryFaceRect: primaryFaceRect
        )
    }
}

private actor FaceExpressionDetector {
    static let shared = FaceExpressionDetector()
    private let detector = CIDetector(
        ofType: CIDetectorTypeFace,
        context: nil,
        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
    )

    func detect(_ image: CGImage) -> (faces: Int, closedEyes: Int, smiles: Int) {
        let features = (detector?.features(
            in: CIImage(cgImage: image),
            options: [CIDetectorSmile: true, CIDetectorEyeBlink: true]
        ) as? [CIFaceFeature]) ?? []
        let closed = features.count { $0.leftEyeClosed || $0.rightEyeClosed }
        let smiles = features.count { $0.hasSmile }
        return (features.count, closed, smiles)
    }
}

/// Lightweight Vision pass for folder duplicate/quality checks (skips face & OCR models).
func inspectPhotoLight(_ image: CGImage) async -> (print: FeaturePrintObservation?, aesthetics: Float?) {
    async let featureTask: FeaturePrintObservation? = try? GenerateImageFeaturePrintRequest().perform(on: image)
    async let aestheticsTask: ImageAestheticsScoresObservation? = try? CalculateImageAestheticsScoresRequest().perform(on: image)
    let (featurePrint, aestheticsResult) = await (featureTask, aestheticsTask)
    let score = aestheticsResult.flatMap { $0.overallScore.isFinite ? $0.overallScore : nil }
    return (featurePrint, score)
}

func inspectPhoto(_ image: CGImage) async -> ReviewFeatures {
    async let featureTask = VisionRequests.perform { try await GenerateImageFeaturePrintRequest().perform(on: image) }
    async let aestheticsTask = VisionRequests.perform { try await CalculateImageAestheticsScoresRequest().perform(on: image) }
    async let smudgeTask = VisionRequests.perform { try await DetectLensSmudgeRequest().perform(on: image) }
    async let facesTask = VisionRequests.perform { try await DetectFaceCaptureQualityRequest().perform(on: image) } ?? []
    async let textTask: [RecognizedTextObservation] = {
        var req = RecognizeTextRequest()
        req.recognitionLevel = .fast
        req.usesLanguageCorrection = false
        return await VisionRequests.perform { try await req.perform(on: image) } ?? []
    }()

    let (featurePrint, aestheticsResult, smudgeResult, faceResults, textObservations) =
        await (featureTask, aestheticsTask, smudgeTask, facesTask, textTask)

    let bestFaceObs = faceResults
        .max { ($0.boundingBox.width * $0.boundingBox.height) < ($1.boundingBox.width * $1.boundingBox.height) }
    let bestFace = faceResults
        .compactMap(\.captureQuality?.score)
        .filter(\.isFinite)
        .max()
    let expressions = faceResults.isEmpty ? (faces: 0, closedEyes: 0, smiles: 0) : await FaceExpressionDetector.shared.detect(image)
    let charCount = textObservations.reduce(0) { sum, obs in
        sum + (obs.topCandidates(1).first?.string.filter { !$0.isWhitespace }.count ?? 0)
    }
    let hasText = textObservations.count >= 3 || charCount >= 25
    let lensSmudgeScore = smudgeResult.flatMap { $0.confidence.isFinite ? $0.confidence : nil }
    let signal: ImageSignal? = aestheticsResult.flatMap { result in
        guard result.overallScore.isFinite else { return nil }
        return ImageSignal(score: result.overallScore, isUtility: result.isUtility,
                           faceQuality: bestFace, hasText: hasText,
                           expressionFaceCount: expressions.faces,
                           closedEyesCount: expressions.closedEyes,
                           smileCount: expressions.smiles,
                           primaryFaceRect: bestFaceObs?.boundingBox.cgRect)
    }
    return ReviewFeatures(fingerprint: .still(image, feature: featurePrint), signal: signal, lensSmudgeScore: lensSmudgeScore)
}

func featureDistance(_ first: FeaturePrintObservation?, _ second: FeaturePrintObservation?) -> Float? {
    guard let first, let second else { return nil }
    return (try? first.distance(to: second)).map(Float.init)
}

enum ReviewScan: Sendable {
    case latest(ReviewBatchSize), resume(ReviewPage)
    case albums([String], ReviewBatchSize, ReviewOrder = .newest)
    case older(ReviewCursor, ReviewBatchSize, albumIDs: [String]?, order: ReviewOrder = .newest)
    case trip(ReviewSource, ReviewBatchSize, after: ReviewCursor? = nil)
}

/// A date window and additional albums are a union, not an intersection.
public struct ReviewSource: Codable, Equatable, Sendable {
    public let dates: DateInterval?
    public let albumIDs: [String]

    public init(dates: DateInterval?, albumIDs: [String]) {
        self.dates = dates
        self.albumIDs = Array(Set(albumIDs)).sorted()
    }
}

public struct ReviewAlbum: Identifiable, Sendable {
    public let id: String
    public let title: String
}

public func reviewAlbums() -> [ReviewAlbum] {
    let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
    return (0..<albums.count).map { index in
        let album = albums.object(at: index)
        return ReviewAlbum(id: album.localIdentifier, title: album.localizedTitle ?? "Untitled album")
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
}

struct ReviewLoad: Sendable {
    let page: ReviewPage
    let groups: [ShotGroup]
}

private func reviewFetchOptions() -> PHFetchOptions {
    let options = PHFetchOptions()
    options.includeHiddenAssets = false
    options.includeAllBurstAssets = true
    options.includeAssetSourceTypes = .typeUserLibrary
    return options
}

func loadReview(_ scan: ReviewScan, allowDownload: Bool, scoreCacheURL: URL? = nil,
                report: @MainActor @Sendable (Int, Int) -> Void) async -> ReviewLoad? {
    let directory = (scoreCacheURL?.deletingLastPathComponent() ?? PhotoReviewStorage.stateDirectory()).appending(path: "Features")
    let plan = reviewPlan(scan)
    guard !Task.isCancelled else { return nil }
    let cache = ReviewFeatureCache(directory: directory)
    let preview: @Sendable (ReviewInput) -> CGImage? = { input in
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [input.shot.id], options: reviewFetchOptions()).firstObject,
              asset.modificationDate == input.modified else { return nil }
        return loadPreview(asset, pixels: CGFloat(MediaFingerprint.stillPixels), allowDownload: allowDownload)
    }
    let video: @Sendable (ReviewInput) async -> MediaFingerprint? = { input in
        guard let duration = input.shot.duration, duration.isFinite, duration > 0,
              let item = await loadVideoPlayerItem(id: input.shot.id, allowDownload: allowDownload,
                                                   modified: input.modified) else { return nil }
        return await analysisVideo(item, duration: duration)
    }
    guard let load = await plan.load(analyze: { inputs in
        await analyzeReview(inputs, cache: cache, preview: preview, video: video, report: report)
    }) else { return nil }
    let previews = await loadPagePreviews(load.groups.flatMap(\.shots), allowDownload: allowDownload)
    guard !Task.isCancelled else { return nil }
    let byID = Dictionary(uniqueKeysWithValues: previews.map { ($0.id, $0) })
    let visible = load.groups.map { group in
        ShotGroup(shots: group.shots.map { byID[$0.id] ?? $0 }, isComparison: group.isComparison, evidence: group.evidence)
    }
    return ReviewLoad(page: load.page, groups: visible)
}

struct ReviewPlan {
    /// Unique IDs in descending capture order, breaking ties by ID.
    var inputs: [ReviewInput]
    var limit: Int
    var after: ReviewCursor?
    var albumIDs: [String]?
    var order: ReviewOrder = .newest
    var saved: ReviewPage?

    func load(analyze: @Sendable ([ReviewInput]) async -> [AnalyzedShot]) async -> ReviewLoad? {
        let scope: SimilarityScope = albumIDs == nil ? .library : .album()
        let page: ReviewPage
        var groups: [ShotGroup]
        if saved != nil || order == .lowestScore {
            let items = await analyze(inputs)
            guard !Task.isCancelled else { return nil }
            groups = groupShots(items, scope: scope)
            if let saved {
                page = saved
            } else {
                let keys = rankedKeys(items.map(\.shot), order: order)
                page = reviewPage(count: keys.count, limit: limit, after: after, albumIDs: albumIDs, order: order,
                                  groups: groups.map { $0.shots.map(\.id) }) { keys[$0] }
            }
        } else {
            let keys = inputs.map { ReviewAssetKey(id: $0.shot.id, date: $0.shot.date) }
            let pending = inputs.indices.compactMap { after?.hasDelivered(keys[$0]) == true ? nil : inputs[$0] }
            let bursts = confirmedBursts(pending.map(\.shot))
            let reserved = Set(bursts.values.flatMap { $0 })
            let visual = pending.indices.compactMap { reserved.contains($0) ? nil : pending[$0] }

            // Count known burst members against capacity, even if they are far apart.
            // Their images are only needed if the burst makes the final page.
            var room = limit, prefixCount = 0
            for (index, input) in pending.enumerated() {
                if room <= 0 { break }
                if let id = input.shot.burst, let burst = bursts[id], reserved.contains(index) {
                    if burst.first == index { room -= burst.count }
                } else {
                    prefixCount += 1
                    room -= 1
                }
            }

            var items = prefixCount == 0 ? [] : await analyze(Array(visual.prefix(prefixCount)))
            guard !Task.isCancelled else { return nil }
            groups = groupShots(items, scope: scope)
            // Only anchors in this prefix can enter the page. A later shot can grow
            // an existing group, but cannot move a new anchor ahead of these groups.
            if let anchor = groups.last?.shots.first?.date {
                let tail = visual.dropFirst(prefixCount).prefix { scope.window(from: anchor, to: $0.shot.date) != nil }
                if !tail.isEmpty {
                    items += await analyze(Array(tail))
                    guard !Task.isCancelled else { return nil }
                    groups = groupShots(items, scope: scope)
                }
            }
            let burstIDs = bursts.values.map { indices in indices.map { pending[$0].shot.id } }
            page = reviewPage(count: keys.count, limit: limit, after: after, albumIDs: albumIDs,
                              groups: groups.map { $0.shots.map(\.id) } + burstIDs,
                              allGroupsKnown: items.count == visual.count) { keys[$0] }
            let selected = Set(page.ids)
            let burstInputs = reserved.sorted().compactMap { selected.contains(pending[$0].shot.id) ? pending[$0] : nil }
            if !burstInputs.isEmpty {
                groups += groupShots(await analyze(burstInputs), scope: scope)
            }
        }
        guard !Task.isCancelled else { return nil }
        let positions = Dictionary(uniqueKeysWithValues: page.ids.enumerated().map { ($1, $0) })
        let visible = groups.compactMap { group -> ShotGroup? in
            let members = group.shots.filter { positions[$0.id] != nil }
            guard !members.isEmpty else { return nil }
            return ShotGroup(shots: members, isComparison: members.count > 1, evidence: members.count > 1 ? group.evidence : nil)
        }.sorted { positions[$0.id]! < positions[$1.id]! }
        return ReviewLoad(page: page, groups: visible)
    }
}

private func reviewPlan(_ scan: ReviewScan) -> ReviewPlan {
    let options = reviewFetchOptions()
    var plan: ReviewPlan
    switch scan {
    case .resume(let saved):
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: saved.ids, options: options)
        plan = ReviewPlan(inputs: reviewInputs(assets), limit: saved.ids.count, albumIDs: saved.albumIDs, saved: saved)
    case .latest(let size):
        plan = ReviewPlan(inputs: reviewInputs(PHAsset.fetchAssets(with: options)), limit: size.rawValue)
    case .albums(let ids, let size, let order):
        plan = ReviewPlan(inputs: albumInputs(ids, options: options), limit: size.rawValue, albumIDs: ids, order: order)
    case .older(let cursor, let size, let ids, let order):
        let inputs = ids.map { albumInputs($0, options: options) } ?? reviewInputs(PHAsset.fetchAssets(with: options))
        plan = ReviewPlan(inputs: inputs, limit: size.rawValue, after: cursor, albumIDs: ids, order: order)
    case .trip(let source, let size, let cursor):
        let stills = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.predicate = stills
        var inputs = albumInputs(source.albumIDs, options: options)
        if let dates = source.dates {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                stills, NSPredicate(format: "creationDate >= %@ AND creationDate < %@", dates.start as NSDate, dates.end as NSDate)
            ])
            inputs += reviewInputs(PHAsset.fetchAssets(with: options))
        }
        plan = ReviewPlan(inputs: inputs, limit: size.rawValue, after: cursor)
    }
    var seen = Set<String>()
    plan.inputs = plan.inputs.filter { seen.insert($0.shot.id).inserted }.sorted {
        let a = $0.shot, b = $1.shot
        return a.date == b.date ? a.id < b.id : (a.date ?? .distantPast) > (b.date ?? .distantPast)
    }
    return plan
}

private func reviewInputs(_ assets: PHFetchResult<PHAsset>) -> [ReviewInput] {
    var inputs: [ReviewInput] = []
    for index in 0..<assets.count {
        if Task.isCancelled { break }
        let asset = assets.object(at: index)
        let kind: Shot.Kind = asset.mediaType == .video ? .video
            : asset.mediaSubtypes.contains(.photoScreenshot) ? .screenshot
            : asset.mediaSubtypes.contains(.photoLive) ? .live : .photo
        let shot = Shot(id: asset.localIdentifier, date: asset.creationDate, kind: kind, favorite: asset.isFavorite,
                        burst: asset.burstIdentifier, width: asset.pixelWidth, height: asset.pixelHeight,
                        preview: nil, duration: kind == .video ? asset.duration : nil)
        inputs.append(ReviewInput(shot: shot, modified: asset.modificationDate))
    }
    return inputs
}

private func loadPagePreviews(_ shots: [Shot], allowDownload: Bool) async -> [Shot] {
    let pixels: CGFloat = shots.count > ReviewBatchSize.quick.rawValue ? 384 : 480
    var results = shots
    await withTaskGroup(of: (Int, CGImage?).self) { group in
        for (index, shot) in shots.enumerated() {
            if Task.isCancelled { break }
            if index >= 4, let (i, image) = await group.next() { results[i].preview = image }
            group.addTask {
                guard !Task.isCancelled,
                      let asset = PHAsset.fetchAssets(withLocalIdentifiers: [shot.id], options: reviewFetchOptions()).firstObject
                else { return (index, nil) }
                return (index, loadPreview(asset, pixels: pixels, allowDownload: allowDownload))
            }
        }
        for await (index, image) in group { results[index].preview = image }
    }
    return results
}

/// Fast single-item loader for Review Later detail (skips Vision/face/OCR analysis).
func loadQuickShot(id: String) -> Shot? {
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: reviewFetchOptions()).firstObject else { return nil }
    let kind: Shot.Kind = switch asset.mediaType {
    case .video: .video
    default: asset.mediaSubtypes.contains(.photoScreenshot) ? .screenshot
        : asset.mediaSubtypes.contains(.photoLive) ? .live : .photo
    }
    let preview = loadPreview(asset, pixels: 480, allowDownload: false)
    return Shot(
        id: id, date: asset.creationDate, kind: kind, favorite: asset.isFavorite,
        burst: asset.burstIdentifier, width: asset.pixelWidth, height: asset.pixelHeight,
        preview: preview, duration: kind == .video ? asset.duration : nil, signal: nil
    )
}

private func albumInputs(_ ids: [String], options: PHFetchOptions) -> [ReviewInput] {
    guard !ids.isEmpty else { return [] }
    let albums = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: ids, options: nil)
    var candidates: [ReviewInput] = []
    for index in 0..<albums.count {
        guard !Task.isCancelled else { break }
        let album = albums.object(at: index)
        guard album.assetCollectionType == .album, album.assetCollectionSubtype == .albumRegular else { continue }
        candidates += reviewInputs(PHAsset.fetchAssets(in: album, options: options))
    }
    return candidates
}

public func loadReviewThumbnail(id: String) -> CGImage? {
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: reviewFetchOptions()).firstObject else { return nil }
    return loadPreview(asset, pixels: 220, allowDownload: false)
}

private final class ComparisonPreviewCache: Sendable {
    static let shared = ComparisonPreviewCache()
    private struct Storage {
        var entries: [String: CGImage] = [:]
        var order: [String] = []
    }
    private let state = Mutex(Storage())
    private let capacity = 16

    func get(_ key: String) -> CGImage? {
        state.withLock { $0.entries[key] }
    }

    func set(_ image: CGImage, for key: String) {
        state.withLock { storage in
            if storage.entries[key] == nil {
                storage.order.append(key)
                if storage.order.count > capacity {
                    let oldest = storage.order.removeFirst()
                    storage.entries.removeValue(forKey: oldest)
                }
            }
            storage.entries[key] = image
        }
    }
}

public func loadComparisonPreview(id: String, allowDownload: Bool) -> CGImage? {
    let key = "\(id)|\(allowDownload)"
    if let cached = ComparisonPreviewCache.shared.get(key) {
        return cached
    }
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: reviewFetchOptions()).firstObject else { return nil }
    let image = loadPreview(asset, pixels: 1800, allowDownload: allowDownload)
    if let image { ComparisonPreviewCache.shared.set(image, for: key) }
    return image
}

private final class PHRequestBox: Sendable {
    private struct State {
        var requestID: PHImageRequestID = PHInvalidImageRequestID
        var resumed = false
        var cancelled = false
    }
    private let state = Mutex(State())

    func setRequestID(_ id: PHImageRequestID) {
        let shouldCancel = state.withLock { s -> Bool in
            s.requestID = id
            return s.cancelled
        }
        if shouldCancel && id != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(id)
        }
    }

    func cancel() {
        let id = state.withLock { s -> PHImageRequestID in
            s.cancelled = true
            return s.requestID
        }
        if id != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(id)
        }
    }

    func claimResume() -> Bool {
        state.withLock { s in
            guard !s.resumed else { return false }
            s.resumed = true
            return true
        }
    }
}

@concurrent
func comparisonImage(id: String, allowDownload: Bool) async -> CGImage? {
    await comparisonImage(id: id, allowDownload: allowDownload, fullSize: false)
}

@concurrent
func comparisonImage(id: String, allowDownload: Bool, fullSize: Bool) async -> CGImage? {
    guard !Task.isCancelled,
          let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: reviewFetchOptions()).firstObject else {
        return nil
    }
    let box = PHRequestBox()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = allowDownload
            options.deliveryMode = .highQualityFormat
            options.resizeMode = fullSize ? .none : .exact
            options.version = .current
            let request = PHImageManager.default().requestImage(
                for: asset, targetSize: fullSize ? PHImageManagerMaximumSize : CGSize(width: 2560, height: 2560),
                contentMode: .aspectFit, options: options
            ) { image, info in
                let cancelled = info?[PHImageCancelledKey] as? Bool == true
                guard cancelled || info?[PHImageResultIsDegradedKey] as? Bool != true, box.claimResume() else { return }
                let pixels = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                continuation.resume(returning: cancelled ? nil : pixels)
            }
            box.setRequestID(request)
        }
    } onCancel: {
        box.cancel()
    }
}

@concurrent
func comparisonMetadata(shot: Shot, allowDownload: Bool) async -> ComparisonMetadata {
    let fallback = ComparisonMetadata(width: shot.width, height: shot.height)
    guard !Task.isCancelled,
          let asset = PHAsset.fetchAssets(withLocalIdentifiers: [shot.id], options: reviewFetchOptions()).firstObject else {
        return fallback
    }
    let kind: PHAssetResourceType = shot.kind == .video ? .video : .photo
    let resource = PHAssetResource.assetResources(for: asset).first { $0.type == kind }
    let bytes = resource?.dataSize.map(Int64.init)
    guard shot.kind != .video else {
        return ComparisonMetadata(width: shot.width, height: shot.height, bytes: bytes)
    }
    let box = PHRequestBox()
    let data: Data? = await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = allowDownload
            options.version = .original
            options.deliveryMode = .highQualityFormat
            let request = PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) {
                data, _, _, _ in
                guard box.claimResume() else { return }
                continuation.resume(returning: data)
            }
            box.setRequestID(request)
        }
    } onCancel: {
        box.cancel()
    }
    let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
    return ComparisonMetadata(width: shot.width, height: shot.height, bytes: bytes ?? data.map { Int64($0.count) },
                              source: source)
}

func loadLivePhoto(id: String, allowDownload: Bool) async -> PHLivePhoto? {
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: reviewFetchOptions()).firstObject,
          asset.mediaSubtypes.contains(.photoLive) else { return nil }
    let box = PHRequestBox()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            let options = PHLivePhotoRequestOptions()
            options.isNetworkAccessAllowed = allowDownload
            options.deliveryMode = .highQualityFormat
            let reqID = PHImageManager.default().requestLivePhoto(
                for: asset,
                targetSize: CGSize(width: 1400, height: 1400),
                contentMode: .aspectFit,
                options: options
            ) { livePhoto, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                guard (!isDegraded || isCancelled), box.claimResume() else { return }
                continuation.resume(returning: isCancelled ? nil : livePhoto)
            }
            box.setRequestID(reqID)
        }
    } onCancel: {
        box.cancel()
    }
}

@MainActor private func analysisVideo(_ item: AVPlayerItem, duration: Double) async -> MediaFingerprint? {
    // AVPlayerItem.asset is main-actor isolated. Transfer a fresh generator once,
    // without sharing it with the player or retaining it for another task.
    nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: item.asset)
    return try? await MediaFingerprint.sample(generator, duration: duration).fingerprint
}

func loadVideoPlayerItem(id: String, allowDownload: Bool) async -> AVPlayerItem? {
    await loadVideoPlayerItem(id: id, allowDownload: allowDownload, modified: nil)
}

private func loadVideoPlayerItem(id: String, allowDownload: Bool, modified: Date?) async -> AVPlayerItem? {
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: reviewFetchOptions()).firstObject,
          asset.mediaType == .video, modified == nil || modified == asset.modificationDate else { return nil }
    let box = PHRequestBox()
    return await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = allowDownload
            options.deliveryMode = .automatic
            let reqID = PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, info in
                let isCancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                guard box.claimResume() else { return }
                continuation.resume(returning: isCancelled ? nil : item)
            }
            box.setRequestID(reqID)
        }
    } onCancel: {
        box.cancel()
    }
}

func loadPreview(_ asset: PHAsset, pixels: CGFloat, allowDownload: Bool) -> CGImage? {
    autoreleasepool {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.isNetworkAccessAllowed = allowDownload
        options.resizeMode = .fast
        options.deliveryMode = .highQualityFormat
        options.version = .current
        var preview: CGImage?
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: pixels, height: pixels),
                                              contentMode: .aspectFit, options: options) { image, _ in
            if let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                preview = cappedPreview(image, to: pixels)
            }
        }
        return preview
    }
}

private func cappedPreview(_ image: CGImage, to pixels: CGFloat) -> CGImage? {
    let ratio = pixels / CGFloat(max(image.width, image.height))
    guard ratio < 1 else { return image }
    let width = max(1, Int(CGFloat(image.width) * ratio))
    let height = max(1, Int(CGFloat(image.height) * ratio))
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
}
