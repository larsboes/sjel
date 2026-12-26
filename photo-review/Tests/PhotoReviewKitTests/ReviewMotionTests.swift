import AVFoundation
import ImageIO
import PhotosUI
import Synchronization
import UniformTypeIdentifiers
@testable import PhotoReviewKit
import XCTest

@MainActor final class ReviewMotionTests: XCTestCase {
    func testGeneratedClipAdvancesAndPausesThroughReviewMotion() async throws {
        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appending(path: "synthetic.mov")
        try await writeMovie(to: movie)

        let motion = await ReviewMotion.load(shot(.video), allowDownload: false, video: { id, download in
            XCTAssertEqual(id, "fixture")
            XCTAssertFalse(download)
            return AVPlayerItem(url: movie)
        }, live: { _, _ in
            XCTFail("A video should not request a Live Photo.")
            return nil
        })
        guard let motion, case .video(let player) = motion else { return XCTFail("Expected a video player.") }
        defer { motion.pause() }
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        let item = try XCTUnwrap(player.currentItem)
        item.add(output)
        player.isMuted = true
        player.play()
        try await waitUntil("a decoded video frame") {
            let time = player.currentTime()
            guard time.seconds > 0 else { return false }
            return output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil
        }
        XCTAssertEqual(player.timeControlStatus, .playing)
        motion.pause()
        XCTAssertEqual(player.timeControlStatus, .paused)
    }

    func testComparisonPlaysPausesAndScrubsTwoFolderMovies() async throws {
        let folder = try makeTemporaryFolder().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appending(path: "a.mov")
        try await writeMovie(to: movie)
        try FileManager.default.copyItem(at: movie, to: folder.appending(path: "b.mov"))
        let report = try await FolderReview.scan(folder)
        let pair = try XCTUnwrap(report.pairs.first)
        let facts = await pair.first.metadata(allowDownload: false)
        XCTAssertEqual(facts.width, side)
        XCTAssertEqual(facts.bytes, pair.first.bytes)
        let poster = await pair.first.image(fullSize: false)
        XCTAssertEqual(poster?.width, side)
        guard case .video(let a) = await pair.first.motion(allowDownload: false),
              case .video(let b) = await pair.second.motion(allowDownload: false) else {
            return XCTFail("Both local players should load.")
        }
        let playback = ComparisonPlayback(left: a, right: b)
        defer { playback.pause() }
        XCTAssertFalse(a.isMuted)
        XCTAssertTrue(b.isMuted)
        playback.audible = .right
        XCTAssertTrue(a.isMuted)
        XCTAssertFalse(b.isMuted)
        try await waitUntil("both timelines") {
            playback.tick()
            return playback.timeline != nil
        }
        playback.play()
        try await waitUntil("both clocks to advance") {
            playback.tick()
            return min(a.currentTime().seconds, b.currentTime().seconds) > 0.2
        }
        XCTAssertEqual(a.currentTime().seconds, b.currentTime().seconds, accuracy: 1 / Double(fps))
        playback.pause()
        XCTAssertEqual(a.rate, 0)
        XCTAssertEqual(b.rate, 0)
        playback.scrub(1)
        try await waitUntil("matching scrub positions") {
            [a, b].allSatisfy { abs($0.currentTime().seconds - 1) < 0.01 }
        }
        playback.play()
        try await waitUntil("the shared end") {
            playback.tick()
            return !playback.playing
        }
        XCTAssertEqual(playback.position, playback.timeline?.duration)
    }

    func testSyntheticLivePhotoPlaysNativeMotionHint() async throws {
        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let id = UUID().uuidString
        let still = folder.appending(path: "synthetic.jpg")
        let movie = folder.appending(path: "synthetic.mov")
        try writeStill(to: still, liveID: id)
        try await writeMovie(to: movie, liveID: id)

        let result = Mutex<Result<PHLivePhoto, any Error>?>(nil)
        let request = PHLivePhoto.request(withResourceFileURLs: [still, movie], placeholderImage: nil,
                                          targetSize: .zero, contentMode: .aspectFit) { photo, info in
            guard info[PHLivePhotoInfoIsDegradedKey] as? Bool != true else { return }
            result.withLock { stored in
                if let photo { stored = .success(photo) }
                else { stored = .failure(info[PHLivePhotoInfoErrorKey] as? any Error ?? FixtureError.failed("Live Photo not created")) }
            }
        }
        defer { PHLivePhoto.cancelRequest(withRequestID: request) }
        try await waitUntil("PhotoKit to pair the synthetic resources") { result.withLock { $0 != nil } }
        let photo = try XCTUnwrap(result.withLock { $0 }).get()
        let motion = await ReviewMotion.load(shot(.live), allowDownload: false, video: { _, _ in
            XCTFail("A Live Photo should not use the standalone video loader.")
            return nil
        }, live: { id, download in
            XCTAssertEqual(id, "fixture")
            XCTAssertFalse(download)
            return photo
        })
        guard case .live(let paired)? = motion else { return XCTFail("Expected a native Live Photo.") }
        let view = PHLivePhotoView(frame: CGRect(x: 0, y: 0, width: 160, height: 160))
        let observer = PlaybackObserver()
        view.delegate = observer
        defer { view.stopPlayback() }
        ReviewMotion.present(paired, in: view)
        XCTAssertTrue(view.livePhoto === photo)
        try await waitUntil("the native Live Photo motion hint to finish") { observer.finished != nil }
        XCTAssertEqual(observer.started, .hint)
        XCTAssertEqual(observer.finished, .hint)
    }

    func testLooseFolderLinksRenamedLivePhotoComponents() async throws {
        let folder = try makeTemporaryFolder().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let liveID = UUID().uuidString
        let photo = folder.appending(path: "still.jpg")
        let movie = folder.appending(path: "renamed-motion.mov")
        try writeStill(to: photo, liveID: liveID)
        try await writeMovie(to: movie, liveID: liveID)
        try FileManager.default.copyItem(at: photo, to: folder.appending(path: "renamed-copy.jpg"))
        let report = try await FolderReview.scan(folder)
        let pair = try XCTUnwrap(report.pairs.first(where: { $0.evidence == .sameBytes }))
        XCTAssertEqual(report.checked, 3)
        let full = await pair.first.fullImage(allowDownload: false)
        let facts = await pair.first.metadata(allowDownload: false)
        XCTAssertEqual(full?.width, side)
        XCTAssertEqual(facts.width, side)
        XCTAssertEqual(facts.bytes, pair.first.bytes)
        XCTAssertTrue(pair.first.companions.contains(movie.lastPathComponent))
        XCTAssertTrue(pair.second.companions.contains(movie.lastPathComponent))

        let store = folder.appending(path: "index.json")
        _ = try await FolderMediaIndexer.index(root: folder, storeURL: store)
        let reloaded = try FolderMediaIndex.load(from: store)
        let jpeg = try XCTUnwrap(reloaded.entries[photo.path])
        let clip = try XCTUnwrap(reloaded.entries[movie.path])
        XCTAssertEqual(jpeg.liveContentID, UUID(uuidString: liveID))
        XCTAssertEqual(clip.liveContentID, jpeg.liveContentID)
        let library = [LibraryMedia(id: "paired", kind: .photo, liveContentID: jpeg.liveContentID)]
        let match = DriveLibraryMatcher(library: library).match(clip)
        XCTAssertEqual(match.candidates.map(\.rule), [.liveContentID])
        XCTAssertEqual(match.uploaded, .unknown)
    }

    func testMatchingVideosAgreeInAllModesAfterCacheReload() async throws {
        let folder = try makeTemporaryFolder().resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: folder) }
        let urls = ["one.mov", "two.mov"].map { folder.appending(path: $0) }
        for url in urls { try await writeMovie(to: url, liveID: UUID().uuidString) }
        let pairs = try await FolderReview.scan(folder)
        XCTAssertEqual(pairs.pairs.map(\.evidence), [.similarVideo])
        let store = folder.appending(path: "index.json")
        _ = try await FolderMediaIndexer.index(root: folder, storeURL: store)
        let index = try FolderMediaIndex.load(from: store)
        XCTAssertEqual(index.findDuplicateGroups().map(\.kind), [.similarVideo])

        let inputs = urls.map { url in
            ReviewInput(shot: Shot(id: url.path, date: Date(timeIntervalSince1970: 100), kind: .video, favorite: false, burst: nil,
                                   width: side, height: side, preview: nil), modified: .distantPast)
        }
        let cache = ReviewFeatureCache(directory: folder.appending(path: "cache"))
        let calls = Mutex(0)
        for expected in [10, 0] {
            calls.withLock { $0 = 0 }
            let items = await VisionRequests.$onPerform.withValue({ calls.withLock { $0 += 1 } }) {
                await analyzeReview(inputs, cache: cache, preview: { _ in nil }, video: { input in
                    let asset = AVURLAsset(url: URL(filePath: input.shot.id))
                    guard let duration = try? await asset.load(.duration).seconds else { return nil }
                    return try? await MediaFingerprint.sample(AVAssetImageGenerator(asset: asset), duration: duration).fingerprint
                }, report: { _, _ in })
            }
            XCTAssertEqual(calls.withLock { $0 }, expected)
            let groups = groupShots(items)
            XCTAssertEqual(groups.map(\.evidence), [.videoSimilarity])
            XCTAssertNil(triageSections(groups).first?.keeper)
        }
    }

    func testMissingLocalMotionFallsBackToStillWithoutTryingOtherLoader() async {
        let motion = await ReviewMotion.load(shot(.live), allowDownload: false, video: { _, _ in
            XCTFail("A missing Live Photo should fall back to a still, not request video.")
            return nil
        }, live: { _, download in
            XCTAssertFalse(download)
            return nil
        })
        XCTAssertNil(motion)
    }

    private final class PlaybackObserver: NSObject, PHLivePhotoViewDelegate {
        var started: PHLivePhotoViewPlaybackStyle?
        var finished: PHLivePhotoViewPlaybackStyle?

        func livePhotoView(_ livePhotoView: PHLivePhotoView, willBeginPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            started = playbackStyle
        }

        func livePhotoView(_ livePhotoView: PHLivePhotoView, didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            finished = playbackStyle
        }
    }

    private enum FixtureError: Error { case failed(String) }
    private let side = 96
    private let fps: Int32 = 12
    private let frameCount = 24

    private func makeTemporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func shot(_ kind: Shot.Kind) -> Shot {
        Shot(id: "fixture", date: nil, kind: kind, favorite: false, burst: nil,
             width: side, height: side, preview: nil)
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        while !condition() {
            guard clock.now < deadline else { throw FixtureError.failed("Timed out waiting for \(description)") }
            try await Task.sleep(for: .milliseconds(12))
        }
    }

    private func writeStill(to url: URL, liveID: String) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        // MakerApple tag 17 is the identifier shared with the movie's QuickTime metadata.
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [kCGImagePropertyMakerAppleDictionary: ["17": liveID]] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func writeMovie(to url: URL, liveID: String? = nil) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264,
                                                                         AVVideoWidthKey: side, AVVideoHeightKey: side])
        let frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side
        ])
        writer.add(video)
        let metadata = try liveID.map { try addLiveMetadata(to: writer, liveID: $0) }
        guard writer.startWriting() else { throw writer.error ?? FixtureError.failed("Could not start writing movie") }
        writer.startSession(atSourceTime: .zero)
        let pool = try XCTUnwrap(frames.pixelBufferPool)
        for index in 0..<frameCount {
            try await waitUntil("the movie writer") { video.isReadyForMoreMediaData || writer.status == .failed }
            var buffer: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer), kCVReturnSuccess)
            let frame = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            if let address = CVPixelBufferGetBaseAddress(frame) { memset(address, Int32(16 + index * 6), CVPixelBufferGetDataSize(frame)) }
            CVPixelBufferUnlockBaseAddress(frame, [])
            guard frames.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: fps)) else {
                throw writer.error ?? FixtureError.failed("Could not append movie frame")
            }
        }
        if let metadata {
            let input = metadata.assetWriterInput
            try await waitUntil("the Live Photo timing track") { input.isReadyForMoreMediaData || writer.status == .failed }
            let still = AVMutableMetadataItem()
            still.keySpace = .quickTimeMetadata
            still.key = "com.apple.quicktime.still-image-time" as NSString
            still.value = NSNumber(value: Int8(0))
            still.dataType = kCMMetadataBaseDataType_SInt8 as String
            let time = CMTime(value: Int64(frameCount / 2), timescale: fps)
            let range = CMTimeRange(start: time, duration: CMTime(value: 1, timescale: fps))
            guard metadata.append(AVTimedMetadataGroup(items: [still], timeRange: range)) else {
                throw writer.error ?? FixtureError.failed("Could not append Live Photo timing")
            }
            input.markAsFinished()
        }
        video.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? FixtureError.failed("Movie export did not finish") }
    }

    private func addLiveMetadata(to writer: AVAssetWriter, liveID: String) throws -> AVAssetWriterInputMetadataAdaptor {
        let identifier = AVMutableMetadataItem()
        identifier.identifier = .quickTimeMetadataContentIdentifier
        identifier.value = liveID as NSString
        identifier.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [identifier]
        let specification = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: "mdta/com.apple.quicktime.still-image-time" as CFString,
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_SInt8
        ]
        var description: CMMetadataFormatDescription?
        let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed, metadataSpecifications: [specification] as CFArray,
            formatDescriptionOut: &description)
        XCTAssertEqual(status, noErr)
        let input = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: try XCTUnwrap(description))
        let metadata = AVAssetWriterInputMetadataAdaptor(assetWriterInput: input)
        writer.add(input)
        return metadata
    }
}
