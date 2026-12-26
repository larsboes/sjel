import AVFoundation
import ImageIO
import SwiftUI

extension FolderReview.Item: ComparisonItem {
    var id: String { url.path }
    var kind: Shot.Kind { duration == nil ? .photo : .video }
    var preview: CGImage? { frames.first?.image }
    var primaryFace: CGRect? { nil }
    var blink: Bool { false }
    var isLensSmudged: Bool { false }

    // Repeat the scanner's local-file check before reopening a path for presentation.
    private var local: Bool {
        (try? FolderReview.validateDirectory(url.deletingLastPathComponent())) != nil
            && FolderReview.fileStamp(url)?.bytes == bytes
    }

    @concurrent func metadata(allowDownload: Bool) async -> ComparisonMetadata {
        guard local else { return ComparisonMetadata() }
        if kind == .video {
            let video = AVURLAsset(url: url)
            guard let track = try? await video.loadTracks(withMediaType: .video).first,
                  let size = try? await track.load(.naturalSize),
                  let transform = try? await track.load(.preferredTransform) else {
                return ComparisonMetadata(bytes: bytes)
            }
            let oriented = size.applying(transform)
            return ComparisonMetadata(width: Int(abs(oriented.width).rounded()),
                                      height: Int(abs(oriented.height).rounded()), bytes: bytes)
        }
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        return ComparisonMetadata(bytes: bytes, source: source)
    }

    func fullImage(allowDownload: Bool) async -> CGImage? {
        await image(fullSize: true)
    }

    @concurrent func image(fullSize: Bool) async -> CGImage? {
        guard !Task.isCancelled, local else { return nil }
        if kind == .video {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            if !fullSize { generator.maximumSize = CGSize(width: 2560, height: 2560) }
            return try? await generator.image(at: .zero).image
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if !fullSize { options[kCGImageSourceThumbnailMaxPixelSize] = 2560 }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    @MainActor func motion(allowDownload: Bool) async -> ReviewMotion? {
        guard kind == .video, local else { return nil }
        return .video(AVPlayer(url: url))
    }
}

public struct FolderComparisonView: View {
    private let pair: FolderReview.Pair
    private let neighbors: [FolderReview.Pair]
    private let rotations: [URL: Int]
    @State private var zoom = ComparisonZoom()
    @State private var previews = ComparisonPreviews()

    public init(pair: FolderReview.Pair, neighbors: [FolderReview.Pair], rotations: [URL: Int]) {
        self.pair = pair
        self.neighbors = neighbors
        self.rotations = rotations
    }

    public var body: some View {
        let items = [pair.first, pair.second]
        let adjacent = neighbors.flatMap { [$0.first, $0.second] }
        let window = PreviewWindow(visible: items.map(\.id), neighbors: adjacent.map(\.id))
        VStack {
            HStack {
                Spacer()
                ComparisonZoomControls(zoom: $zoom, hasFaces: false)
            }
            ComparisonSurface(items: items, previews: previews, allowDownload: false, zoom: $zoom,
                              rotations: Dictionary(uniqueKeysWithValues: items.map { ($0.id, rotations[$0.url, default: 0]) })) {
                item, _ in
                Text(item.url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                    .help(item.url.lastPathComponent).textSelection(.enabled)
            } footer: { _, _ in
                EmptyView()
            }
        }
        .onChange(of: window, initial: true) { _, window in
            let sources = items + adjacent
            previews.show(window, allowDownload: false) { id, _ in
                await sources.first { $0.id == id }?.image(fullSize: false)
            }
        }
        .onDisappear { previews.stop() }
    }
}
