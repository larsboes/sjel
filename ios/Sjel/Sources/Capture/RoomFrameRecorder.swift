import ARKit
import CoreImage
import os
import RoomsKit
import UIKit

private let log = Logger(subsystem: "io.github.larsboes.sjel", category: "room-capture")

/// Records photos, camera poses and seed points while RoomPlan scans, for a Gaussian splat trained on the Mac.
///
/// It polls `ARSession.currentFrame` and never sets the session's delegate or configuration, because RoomPlan
/// runs the session and may use both. Every failure here ends in a log line and never reaches the room save.
///
/// Photos belong to a segment: one attempt at scanning one room. Discarding a room drops its photos.
@MainActor @Observable
final class RoomFrameRecorder {
    enum Outcome: Equatable {
        case saved(photos: Int)
        case nothingRecorded
        case failed
    }

    static let pollInterval = Duration.milliseconds(100)
    /// Frames copied but not yet written. More are dropped, so memory stays bounded at a few megabytes each.
    static let maxInFlight = 2
    static let minFreeBytes: Int64 = 2_000_000_000
    static let maxWriteFailures = 3
    /// After `ARSession.run` with a world map, the last frames of the old coordinate system can still report
    /// normal tracking. This skips them. ARKit then reports limited tracking until it finds its place in the map.
    static let worldMapSettleTime: TimeInterval = 2

    /// Turning it off pauses recording and keeps the photos taken so far.
    var isEnabled = true
    weak var walk: GuidedWalk?
    private(set) var hint: FrameSelector.Hint? = .start
    private(set) var photoCount = 0
    /// Why no more photos are taken, for the scan screen.
    private(set) var notice: String?
    var isFull: Bool { photoCount >= FrameSelector.maxFrames }

    @ObservationIgnored private weak var session: ARSession?
    @ObservationIgnored private var segment = 0
    @ObservationIgnored private var selector = FrameSelector()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var writer: RoomCaptureWriter?
    @ObservationIgnored private var writes: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var nextFrame = 0
    @ObservationIgnored private var countBySegment: [Int: Int] = [:]
    @ObservationIgnored private var discarded = Set<Int>()
    @ObservationIgnored private var lastTimestamp: TimeInterval = 0
    @ObservationIgnored private var writeFailures = 0
    @ObservationIgnored private var isFinishing = false
    @ObservationIgnored private var tally = Tally()

    private struct Tally {
        var seen = 0, notTracking = 0, tooFast = 0, busy = 0, handedOver = 0, withDepth = 0
    }

    /// Starts recording one room.
    func start(_ session: ARSession, segment: Int, loadsWorldMap: Bool) {
        guard !isFinishing else { return }
        stop()
        self.session = session
        self.segment = segment
        selector = FrameSelector(settleTime: loadsWorldMap ? Self.worldMapSettleTime : 0)
        hint = selector.hint
        if writer == nil {
            Task.detached(priority: .utility) { RoomCaptureWriter.removeStaleRecordings() }
        }
        let free = try? URL.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let free, free < Self.minFreeBytes {
            notice = "Storage full"
            log.error("No room photos: \(free) bytes free")
            return
        }
        notice = nil
        writeFailures = 0
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.poll()
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    /// Stops taking photos. Photos already taken stay.
    func stop() {
        guard pollTask != nil else { return }
        pollTask?.cancel()
        pollTask = nil
        let tally = tally
        self.tally = Tally()
        // `withDepth` answers whether RoomPlan leaves scene depth on in a session the app created.
        log.notice("""
        Room \(self.segment): \(tally.handedOver) photos, \(tally.withDepth) with scene depth, from \(tally.seen) frames. \
        Skipped \(tally.notTracking) without tracking, \(tally.tooFast) too fast, \(tally.busy) while writing.
        """)
    }

    func hasPhotos(segment: Int) -> Bool { countBySegment[segment, default: 0] > 0 }

    static func logAlignment(_ alignment: RoomAlignment?) {
        guard let alignment else {
            log.error("No element of the scanned rooms is in the built structure. The capture keeps the identity transform.")
            return
        }
        let offset = Int((alignment.worstRoomOffset * 100).rounded())
        let elementOffset = Int((alignment.worstElementOffset * 100).rounded())
        let line = "Structure transform: \(alignment.agreeing) of \(alignment.matched) elements agree, "
            + "worst room is \(offset) cm off, worst element \(elementOffset) cm"
        if alignment.fitsAllRooms {
            log.notice("\(line, privacy: .public)")
        } else {
            log.error("\(line, privacy: .public). One transform cannot describe every room.")
        }
    }

    /// Drops the photos and points of one room attempt.
    func discard(segment: Int) {
        if segment == self.segment { stop() }
        discarded.insert(segment)
        walk?.captured[segment] = nil
        countBySegment[segment] = nil
        updateCount()
        guard let writer else { return }
        Task { await writer.discard(segment) }
    }

    /// Deletes the recording. Does nothing while `finish` moves it into place.
    func cancel() {
        guard !isFinishing else { return }
        stop()
        guard let writer else { return }
        self.writer = nil
        let writes = Array(writes.values)
        Task {
            for write in writes { await write.value }
            await writer.removeAll()
        }
    }

    /// Saves the photos of `segments` as one capture beside the vault scan with the same stamp.
    func finish(segments: Set<Int>, flat: String, stamp: String, roomFromCapture: [Double], alignmentError: Double?,
                store: CaptureStore = .phone) async -> Outcome {
        stop()
        guard let writer, !isFinishing else { return .nothingRecorded }
        isFinishing = true
        defer {
            isFinishing = false
            self.writer = nil
        }
        for write in Array(writes.values) { await write.value }
        do {
            let count = try await writer.finish(
                segments: segments, flat: flat, stamp: stamp, device: Self.deviceModel,
                roomFromCapture: roomFromCapture, alignmentError: alignmentError, store: store
            )
            return count > 0 ? .saved(photos: count) : .nothingRecorded
        } catch {
            log.error("Could not keep the room photos: \(error.localizedDescription)")
            await writer.removeAll()
            return .failed
        }
    }

    /// The hardware model, such as `iPhone15,2`. The device name can hold the owner's name.
    private static var deviceModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private func poll() {
        guard isEnabled, !isFull, notice == nil, let session else { return }
        let heat = ProcessInfo.processInfo.thermalState
        guard heat != .critical else { return }
        // ARKit stops delivering frames when an app holds on to them, so the frame never leaves this pool.
        autoreleasepool {
            guard let frame = session.currentFrame, frame.timestamp != lastTimestamp else { return }
            lastTimestamp = frame.timestamp
            tally.seen += 1
            let camera = frame.camera
            let goal = walk?.match(frame)
            if walk?.aligned == false { return }
            let isTracking = if case .normal = camera.trackingState { true } else { false }
            let sample = CameraSample(
                timestamp: frame.timestamp, isTracking: isTracking, pose: camera.transform,
                blurPerRadianPerSecond: camera.intrinsics.columns.0.x * Float(camera.exposureDuration)
            )
            defer {
                if hint != selector.hint { hint = selector.hint }
            }
            switch selector.consider(sample, spacing: heat == .serious ? 2 : 1) {
            case .keep: break
            case .notTracking: tally.notTracking += 1; return
            case .tooFast: tally.tooFast += 1; return
            case .settling, .tooClose: return
            }
            guard writes.count < Self.maxInFlight else { tally.busy += 1; return }
            guard let recorded = RecordedFrame(copying: frame, segment: segment) else { return }
            if nextFrame == 0 { logSetup(session, frame) }
            selector.markKept(sample)
            tally.handedOver += 1
            if recorded.depth != nil { tally.withDepth += 1 }
            write(recorded, goal: goal)
        }
    }

    private func write(_ frame: RecordedFrame, goal: Int?) {
        let writer = writer ?? RoomCaptureWriter()
        self.writer = writer
        let index = nextFrame
        nextFrame += 1
        writes[index] = Task(priority: .utility) { [weak self] in
            let result = await writer.add(frame, index: index)
            self?.wrote(index, segment: frame.segment, result, goal: goal)
        }
    }

    private func wrote(_ index: Int, segment: Int, _ result: Result<Bool, any Error>, goal: Int?) {
        writes[index] = nil
        switch result {
        case .success(true):
            writeFailures = 0
            guard !discarded.contains(segment) else { return }
            if let goal { walk?.captured[segment, default: []].insert(goal) }
            countBySegment[segment, default: 0] += 1
            updateCount()
        case .success(false):
            break
        case .failure(let error):
            log.error("Could not write a room photo: \(error.localizedDescription)")
            writeFailures += 1
            if writeFailures >= Self.maxWriteFailures { notice = "Photos stopped" }
        }
    }

    private func updateCount() { photoCount = countBySegment.values.reduce(0, +) }

    private func logSetup(_ session: ARSession, _ frame: ARFrame) {
        let semantics = session.configuration?.frameSemantics ?? []
        let size = frame.camera.imageResolution
        log.notice("""
        Session: \(Int(size.width))x\(Int(size.height)), \
        depth requested \(semantics.contains(.sceneDepth)), smoothed depth requested \(semantics.contains(.smoothedSceneDepth)), \
        depth present \(frame.sceneDepth != nil), smoothed depth present \(frame.smoothedSceneDepth != nil), \
        session has a delegate \(session.delegate != nil)
        """)
    }
}

/// Copies of what one `ARFrame` holds. `@unchecked`: nothing changes the pixel buffer after `init`.
struct RecordedFrame: @unchecked Sendable {
    let segment: Int
    let image: CVPixelBuffer
    let intrinsics: CameraIntrinsics
    let pose: simd_float4x4
    let depth: DepthGrid?
    /// Used only without depth.
    let featurePoints: [SIMD3<Float>]
}

extension RecordedFrame {
    init?(copying frame: ARFrame, segment: Int) {
        guard let image = frame.capturedImage.copied() else { return nil }
        let camera = frame.camera
        let depth = (frame.sceneDepth ?? frame.smoothedSceneDepth).flatMap { DepthGrid($0) }
        self.init(
            segment: segment, image: image,
            intrinsics: CameraIntrinsics(
                arKit: camera.intrinsics,
                width: Int(camera.imageResolution.width), height: Int(camera.imageResolution.height)
            ).scaled(toWidth: CVPixelBufferGetWidth(image), height: CVPixelBufferGetHeight(image)),
            pose: camera.transform, depth: depth,
            featurePoints: depth == nil ? frame.rawFeaturePoints?.points ?? [] : []
        )
    }

    func collectPoints(lidar: inout SeedCloud, features: inout SeedCloud) {
        let colors = CameraColors(image)
        if let depth {
            for sample in depth.unproject(intrinsics: intrinsics, pose: pose) {
                lidar.insert(SeedPoint(position: sample.position, color: colors[sample.x, sample.y]))
            }
        } else {
            for point in featurePoints {
                guard let pixel = intrinsics.pixel(of: point, pose: pose) else { continue }
                features.insert(SeedPoint(position: point, color: colors[pixel.x, pixel.y]))
            }
        }
    }
}

/// Owns the temporary recording: encodes photos, collects seed points and moves the result into place.
actor RoomCaptureWriter {
    static let jpegQuality = 0.85
    static let maxLongSide = 1920
    static let folderPrefix = "room-recording-"
    static let staleAfter: TimeInterval = 6 * 3600

    private struct Segment {
        var frames: [(index: Int, frame: NerfstudioTransforms.Frame)] = []
        var lidar = SeedCloud()
        var features = SeedCloud()
    }

    let folder: URL
    private var segments: [Int: Segment] = [:]
    private var discarded = Set<Int>()
    private let context = CIContext(options: [.cacheIntermediates: false])

    init(in parent: URL = .temporaryDirectory) {
        folder = parent.appending(path: Self.folderPrefix + UUID().uuidString, directoryHint: .isDirectory)
    }

    /// Deletes recordings that a crash or a killed app left behind.
    static func removeStaleRecordings(in parent: URL = .temporaryDirectory, now: Date = .now) {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for folder in folders where folder.lastPathComponent.hasPrefix(folderPrefix) {
            let changed = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if let changed, now.timeIntervalSince(changed) > staleAfter { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// - Returns: false when the frame's room was discarded in the meantime.
    func add(_ frame: RecordedFrame, index: Int) -> Result<Bool, any Error> {
        guard !discarded.contains(frame.segment) else { return .success(false) }
        let path = "\(CaptureFiles.images)/frame_\(String(format: "%05d", index)).jpg"
        let intrinsics = frame.intrinsics.fitted(longSide: Self.maxLongSide)
        do {
            try autoreleasepool { try writeJPEG(frame.image, as: intrinsics, to: folder.appending(path: path)) }
        } catch {
            return .failure(error)
        }
        // Taken out of the dictionary while it changes, so Swift does not copy every point.
        var segment = segments.removeValue(forKey: frame.segment) ?? Segment()
        segment.frames.append((index, .init(filePath: path, pose: frame.pose, intrinsics: intrinsics)))
        frame.collectPoints(lidar: &segment.lidar, features: &segment.features)
        segments[frame.segment] = segment
        return .success(true)
    }

    func discard(_ segment: Int) {
        discarded.insert(segment)
        for entry in segments.removeValue(forKey: segment)?.frames ?? [] {
            try? FileManager.default.removeItem(at: folder.appending(path: entry.frame.file_path))
        }
    }

    func removeAll() {
        segments = [:]
        try? FileManager.default.removeItem(at: folder)
    }

    /// - Returns: the number of photos saved. With none, no capture is written.
    func finish(segments kept: Set<Int>, flat: String, stamp: String, device: String,
                roomFromCapture: [Double], alignmentError: Double?, store: CaptureStore) throws -> Int {
        for id in Array(segments.keys) where !kept.contains(id) { discard(id) }
        let ordered = segments.keys.sorted().compactMap { segments[$0] }
        let frames = ordered.flatMap(\.frames).sorted { $0.index < $1.index }.map(\.frame)
        guard !frames.isEmpty else {
            removeAll()
            return 0
        }
        // LiDAR points are denser and cleaner, so with any of them the feature points are left out.
        let hasDepth = ordered.contains { !$0.lidar.points.isEmpty }
        var merged = SeedCloud(limit: .max)
        for segment in ordered {
            for point in (hasDepth ? segment.lidar : segment.features).points { merged.insert(point) }
        }
        if !merged.points.isEmpty {
            try SeedCloud.ply(merged.points).write(to: folder.appending(path: CaptureFiles.points))
        }
        try NerfstudioTransforms(frames: frames, hasPoints: !merged.points.isEmpty).encoded()
            .write(to: folder.appending(path: CaptureFiles.transforms))
        let manifest = try RoomCaptureManifest(
            flat: flat, stamp: stamp, device: device, frame_count: frames.count,
            has_depth: hasDepth, room_from_capture: roomFromCapture, alignment_error_m: alignmentError
        )
        try store.install(
            folder, kind: CaptureFiles.rooms, owner: flat, stamp: stamp,
            manifestName: CaptureFiles.captureManifest, manifest: CaptureStore.encoder.encode(manifest)
        )
        log.notice("Kept \(frames.count) room photos and \(merged.points.count) seed points, from LiDAR: \(hasDepth)")
        segments = [:]
        return frames.count
    }

    private func writeJPEG(_ buffer: CVPixelBuffer, as size: CameraIntrinsics, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var image = CIImage(cvPixelBuffer: buffer)
        if size.width != CVPixelBufferGetWidth(buffer) {
            image = image
                .transformed(by: CGAffineTransform(
                    scaleX: Double(size.width) / image.extent.width, y: Double(size.height) / image.extent.height
                ))
                .cropped(to: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        }
        try context.writeJPEGRepresentation(
            of: image, to: url, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): Self.jpegQuality]
        )
    }
}

extension DepthGrid {
    init?(_ data: ARDepthData) {
        guard let depth: [Float] = data.depthMap.values(kCVPixelFormatType_DepthFloat32) else { return nil }
        self.init(
            width: CVPixelBufferGetWidth(data.depthMap), height: CVPixelBufferGetHeight(data.depthMap),
            depth: depth,
            confidence: data.confidenceMap?.values(kCVPixelFormatType_OneComponent8) ?? []
        )
    }
}

/// RGB values of ARKit's full-range BT.601 camera image. Another pixel format gives grey.
private final class CameraColors {
    private let buffer: CVPixelBuffer
    private var luma: UnsafePointer<UInt8>?
    private var chroma: UnsafePointer<UInt8>?
    private var lumaStride = 0
    private var chromaStride = 0

    init(_ buffer: CVPixelBuffer) {
        self.buffer = buffer
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
              let lumaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chromaBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return }
        luma = UnsafePointer(lumaBase.assumingMemoryBound(to: UInt8.self))
        chroma = UnsafePointer(chromaBase.assumingMemoryBound(to: UInt8.self))
        lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    }

    deinit { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }

    subscript(x: Int, y: Int) -> SIMD3<UInt8> {
        guard let luma, let chroma else { return SIMD3(repeating: 128) }
        let l = Float(luma[y * lumaStride + x])
        let pair = (y / 2) * chromaStride + (x / 2) * 2
        let cb = Float(chroma[pair]) - 128, cr = Float(chroma[pair + 1]) - 128
        func byte(_ value: Float) -> UInt8 { UInt8(min(255, max(0, value.rounded()))) }
        return SIMD3(byte(l + 1.402 * cr), byte(l - 0.344136 * cb - 0.714136 * cr), byte(l + 1.772 * cb))
    }
}

extension CVPixelBuffer {
    /// A deep copy, so ARKit gets its own buffer back at once.
    func copied() -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(
            nil, CVPixelBufferGetWidth(self), CVPixelBufferGetHeight(self), CVPixelBufferGetPixelFormatType(self),
            options, &created
        )
        guard let copy = created, CVPixelBufferGetPlaneCount(copy) == CVPixelBufferGetPlaneCount(self) else { return nil }
        CVBufferPropagateAttachments(self, copy)
        CVPixelBufferLockBaseAddress(self, .readOnly)
        CVPixelBufferLockBaseAddress(copy, [])
        defer {
            CVPixelBufferUnlockBaseAddress(copy, [])
            CVPixelBufferUnlockBaseAddress(self, .readOnly)
        }
        // The camera image is planar. ARKit has no other capture format.
        guard CVPixelBufferIsPlanar(self) else { return nil }
        for plane in 0..<CVPixelBufferGetPlaneCount(self) {
            guard let from = CVPixelBufferGetBaseAddressOfPlane(self, plane),
                  let to = CVPixelBufferGetBaseAddressOfPlane(copy, plane) else { return nil }
            let fromStride = CVPixelBufferGetBytesPerRowOfPlane(self, plane)
            let toStride = CVPixelBufferGetBytesPerRowOfPlane(copy, plane)
            for row in 0..<CVPixelBufferGetHeightOfPlane(self, plane) {
                memcpy(to + row * toStride, from + row * fromStride, min(fromStride, toStride))
            }
        }
        return copy
    }

    /// The values of a one-channel buffer without row padding, or nil for another pixel format.
    func values<Value>(_ format: OSType) -> [Value]? {
        guard CVPixelBufferGetPixelFormatType(self) == format else { return nil }
        CVPixelBufferLockBaseAddress(self, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(self, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(self) else { return nil }
        let width = CVPixelBufferGetWidth(self), rowBytes = CVPixelBufferGetBytesPerRow(self)
        var result: [Value] = []
        result.reserveCapacity(width * CVPixelBufferGetHeight(self))
        for row in 0..<CVPixelBufferGetHeight(self) {
            let start = (base + row * rowBytes).assumingMemoryBound(to: Value.self)
            result.append(contentsOf: UnsafeBufferPointer(start: start, count: width))
        }
        return result
    }
}
