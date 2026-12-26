import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Review suggestions only. No session store, Photos writes, or network previews.
public enum ReviewDryRun {
    public static let limit = ReviewBatchSize.focused.rawValue

    public struct Result: Sendable {
        public let url: URL
        public let summary: Summary
    }

    public struct Summary: Sendable {
        public let selected: Int
        public let reviewed: Int
        public let missingPreviews: Int
        public let comparisonGroups: Int
        public let keeperHints: Int
        public let referenceCandidates: Int
        public let qualityChecks: Int
        public let videos: Int
        public let livePhotos: Int
    }

    public enum Failure: LocalizedError {
        case photosAccess, emptyLibrary, cancelled

        public var errorDescription: String? {
            switch self {
            case .photosAccess: "Photos access is not available. Run with --request-access to ask macOS, or check System Settings → Privacy & Security → Photos."
            case .emptyLibrary: "No recent visible photo or video items were available."
            case .cancelled: "The dry run did not complete."
            }
        }
    }

    public static func run(requestAccess: Bool = false) async throws -> Result {
        var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if access == .notDetermined, requestAccess {
            access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard access == .authorized || access == .limited else { throw Failure.photosAccess }

        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = .typeUserLibrary
        options.predicate = NSPredicate(format: "mediaType IN %@", [PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue])
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = limit
        let assets = PHAsset.fetchAssets(with: options)
        let ids = (0..<min(limit, assets.count)).map { assets.object(at: $0).localIdentifier }
        guard !ids.isEmpty else { throw Failure.emptyLibrary }
        let page = ReviewPage(ids: ids, next: nil)
        guard let load = await loadReview(.resume(page), allowDownload: false, report: { _, _ in }) else {
            throw Failure.cancelled
        }

        let report = render(load, limitedAccess: access == .limited)
        let fm = FileManager.default
        let appSupport = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = PhotoReviewStorage.stateDirectory(applicationSupport: appSupport)
            .appending(path: "DryRuns/\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appending(path: "review.html")
        try Data(report.html.utf8).write(to: url, options: .atomic)
        return Result(url: url, summary: report.summary)
    }

    static func render(_ load: ReviewLoad, limitedAccess: Bool = false) -> (html: String, summary: Summary) {
        let shots = load.groups.flatMap(\.shots)
        let previews = Dictionary(uniqueKeysWithValues: shots.compactMap { shot in
            shot.preview.flatMap(jpeg).map { (shot.id, $0) }
        })
        let labels = Dictionary(uniqueKeysWithValues: load.page.ids.enumerated().map { ($0.element, $0.offset + 1) })
        let sections = triageSections(load.groups)
        var body = ""
        let references = referenceSection(load.groups)?.shots.count ?? 0
        var matches = 0, hints = 0, quality = 0
        for section in sections {
            let title: String
            let note: String
            let keeper: KeeperHint?
            if section.isComparison {
                matches += 1
                keeper = section.shots.allSatisfy { previews[$0.id] != nil } ? section.keeper : nil
                if keeper != nil { hints += 1 }
                title = "Compare · \(section.shots.count) from the same burst or a similar moment"
                note = section.note ?? "Similar does not mean identical. Keep more than one if they tell different parts of the story."
            } else {
                keeper = nil
                title = section.title
                note = section.note ?? "No automated keeper or discard recommendation."
                if section.category == .quality { quality += section.shots.count }
            }
            body += "<section><h2>\(title)</h2><p>\(note)</p><div class=grid>"
            for shot in section.shots {
                guard let label = labels[shot.id] else { continue }
                let date = shot.date?.formatted(date: .abbreviated, time: .standard) ?? "Unknown capture date"
                let duration = shot.duration.map { " · \($0.formatted(.number.precision(.fractionLength(0)))) s" } ?? ""
                let image = previews[shot.id].map {
                    "<img alt=\"Preview for item \(label)\" src=\"data:image/jpeg;base64,\($0.base64EncodedString())\">"
                } ?? "<div class=missing>No local preview</div>"
                let badge = if let keeper, keeper.id == shot.id {
                    keeper.reason == .favorite ? "Suggested keeper · already a favorite" : keeper.reason.rawValue
                } else {
                    shot.favorite ? "Already a favorite" : ""
                }
                let hint = badge.isEmpty ? "" : "<small>\(badge)</small>"
                let motion = shot.kind == .live || shot.kind == .video ? "<small>Play in Photos before deciding</small>" : ""
                let reference = section.isComparison && ReviewBucket(for: shot) == .reference ? "<small>Possible reference</small>" : ""
                body += """
                    <article>\(image)<strong>#\(label) · \(shot.kind.rawValue)\(duration)</strong>
                    <div>\(date)</div>\(hint)\(reference)\(motion)</article>
                    """
            }
            body += "</div></section>"
        }
        let summary = Summary(selected: load.page.ids.count, reviewed: shots.count,
                              missingPreviews: shots.count - previews.count, comparisonGroups: matches,
                              keeperHints: hints, referenceCandidates: references, qualityChecks: quality,
                              videos: shots.count { $0.kind == .video }, livePhotos: shots.count { $0.kind == .live })
        let scope = limitedAccess ? "Limited Photos access; this batch covers only the assets available to the app." : "Newest first by capture date, numbered before grouping."
        let html = """
            <!doctype html><html lang=en><head><meta charset=utf-8><meta name=viewport content="width=device-width, initial-scale=1">
            <meta http-equiv=Content-Security-Policy content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
            <title>Photo Review · Dry Run</title>
            <style>
            :root{color-scheme:light dark}body{font:1rem system-ui;margin:2rem auto;padding:0 1rem;max-width:75rem}
            section{border-top:1px solid GrayText;padding:1rem 0}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(12rem,1fr));gap:1rem}
            article{max-width:24rem}img,.missing{width:100%;height:13rem;object-fit:contain;background:Canvas;border:1px solid GrayText}
            .missing{display:grid;place-items:center}strong,small{display:block}small{margin-top:.25em}
            </style></head><body><h1>Photo Review · Dry Run</h1>
            <p>\(summary.reviewed) of \(summary.selected) selected items loaded; \(summary.missingPreviews) without a local preview.
            \(summary.comparisonGroups) comparison groups, \(summary.keeperHints) keeper hints,
            \(summary.referenceCandidates) reference candidates, \(summary.qualityChecks) quality checks,
            \(summary.videos) videos, and \(summary.livePhotos) Live Photos.</p>
            <p>\(scope) No iCloud downloads. No changes to Photos or saved review marks.</p>
            <p>This private report contains previews. Keep it on this Mac. ‘Check’ is not a discard recommendation.</p>
            \(body)</body></html>
            """
        return (html, summary)
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
