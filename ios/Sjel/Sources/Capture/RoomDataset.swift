import Foundation
import RoomsKit
import simd

/// One look at the camera, taken from an `ARFrame` without keeping the frame.
struct CameraSample {
    let timestamp: TimeInterval
    /// True only for ARKit's `.normal` tracking state.
    let isTracking: Bool
    /// Camera-to-world.
    let pose: simd_float4x4
    /// Focal length in pixels times the exposure time: the smear in pixels per radian per second.
    let blurPerRadianPerSecond: Float
}

/// Picks the frames worth training on: sharp, tracked, and different from the last kept one.
struct FrameSelector {
    static let minDistance: Float = 0.08
    static let minAngle: Float = 8 * .pi / 180
    /// Estimate, not measured. The recorder logs how many frames this limit rejects.
    static let maxBlurPixels: Float = 6
    /// Assumed distance to the surfaces in view, to turn walking speed into image motion.
    static let assumedDepth: Float = 1.5
    /// A longer gap between two samples says nothing about the current speed.
    static let maxSampleGap: TimeInterval = 0.5
    static let maxFrames = 600

    enum Decision: Equatable { case keep, settling, notTracking, tooFast, tooClose }

    enum Hint: String, CaseIterable {
        case start = "Include the floor and corners. Keep some of the last view in each photo."
        case slow = "Slow down. The camera is skipping blurry photos."
        case overlap = "Return to the last view. Pan slowly across the gap."
        case height = "Scan the same wall again with the phone about 30 cm higher or lower."
    }

    private(set) var hint: Hint? = .start
    private var holdUntil: TimeInterval = 0
    private var fastSamples = 0
    private var poses: [simd_float4x4] = []
    private var lastHeightPair = 0

    /// Samples in the first seconds are ignored. See `RoomFrameRecorder.worldMapSettleTime`.
    private let settleTime: TimeInterval
    private var firstTimestamp: TimeInterval?
    private var previous: CameraSample?

    init(settleTime: TimeInterval = 0) { self.settleTime = settleTime }

    /// - Parameter spacing: multiplies the distance and angle limits, to record less when the iPhone is hot.
    mutating func consider(_ sample: CameraSample, spacing: Float = 1) -> Decision {
        if sample.timestamp >= holdUntil {
            hint = poses.count - lastHeightPair >= 10 ? .height : .start
        }
        let start = firstTimestamp ?? sample.timestamp
        firstTimestamp = start
        guard sample.timestamp - start >= settleTime else { return .settling }
        guard sample.isTracking else {
            previous = nil
            fastSamples = 0
            hint = nil
            holdUntil = 0
            return .notTracking
        }
        defer { previous = sample }
        // The speed needs two recent samples.
        guard let previous else { return .settling }
        let elapsed = sample.timestamp - previous.timestamp
        guard elapsed > 0, elapsed <= Self.maxSampleGap else {
            fastSamples = 0
            return .settling
        }
        let turn = Self.angle(previous.pose, sample.pose) / Float(elapsed)
        let walk = Self.distance(previous.pose, sample.pose) / Float(elapsed)
        guard (turn + walk / Self.assumedDepth) * sample.blurPerRadianPerSecond <= Self.maxBlurPixels else {
            fastSamples += 1
            if fastSamples >= 4 {
                hint = .slow
                holdUntil = sample.timestamp + 2
            }
            return .tooFast
        }
        fastSamples = 0
        if let lastKept = poses.last,
           Self.distance(lastKept, sample.pose) < Self.minDistance * spacing,
           Self.angle(lastKept, sample.pose) < Self.minAngle * spacing {
            return .tooClose
        }
        return .keep
    }

    /// Call when the writer took the frame. A frame that a busy writer dropped is not marked, so the next one is tried.
    mutating func markKept(_ sample: CameraSample) {
        let pose = sample.pose
        if let last = poses.last,
           Self.distance(last, pose) > 0.6 || Self.angle(last, pose) > 40 * .pi / 180 {
            hint = .overlap
            holdUntil = sample.timestamp + 3
        }
        // Nearby cameras facing the same way at different heights suggest a second pass.
        // Keep only poses, bounded by maxFrames. Never inspect a photo for coaching.
        if poses.reversed().contains(where: { earlier in
            let delta = pose.columns.3 - earlier.columns.3
            return abs(delta.y) >= 0.3 && delta.x * delta.x + delta.z * delta.z <= 1.2 * 1.2
                && simd_dot(earlier.columns.2, pose.columns.2) >= cos(Float.pi / 6)
        }) {
            lastHeightPair = poses.count + 1
        }
        poses.append(pose)
    }

    static func distance(_ a: simd_float4x4, _ b: simd_float4x4) -> Float {
        simd_distance(a.columns.3, b.columns.3)
    }

    /// Rotation between two poses in radians. The chord length stays exact for small angles, unlike `acos` of the trace.
    static func angle(_ a: simd_float4x4, _ b: simd_float4x4) -> Float {
        let squared = simd_distance_squared(a.columns.0, b.columns.0)
            + simd_distance_squared(a.columns.1, b.columns.1)
            + simd_distance_squared(a.columns.2, b.columns.2)
        return 2 * asin(min(1, sqrt(squared / 8)))
    }
}

/// Pinhole intrinsics in pixels, measured from the top-left corner of the image as Nerfstudio and COLMAP do.
struct CameraIntrinsics: Equatable {
    let fx: Double, fy: Double, cx: Double, cy: Double
    let width: Int, height: Int

    init(fx: Double, fy: Double, cx: Double, cy: Double, width: Int, height: Int) {
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.width = width
        self.height = height
    }

    /// ARKit measures the principal point from the centre of the top-left pixel (`ARCamera.h`), half a pixel further in.
    init(arKit matrix: simd_float3x3, width: Int, height: Int) {
        self.init(
            fx: Double(matrix.columns.0.x), fy: Double(matrix.columns.1.y),
            cx: Double(matrix.columns.2.x) + 0.5, cy: Double(matrix.columns.2.y) + 0.5,
            width: width, height: height
        )
    }

    func scaled(toWidth newWidth: Int, height newHeight: Int) -> CameraIntrinsics {
        let sx = Double(newWidth) / Double(width), sy = Double(newHeight) / Double(height)
        return CameraIntrinsics(fx: fx * sx, fy: fy * sy, cx: cx * sx, cy: cy * sy, width: newWidth, height: newHeight)
    }

    /// The same shape with a long side of at most `limit`. Never enlarges.
    func fitted(longSide limit: Int) -> CameraIntrinsics {
        let long = max(width, height)
        guard long > limit else { return self }
        let scale = Double(limit) / Double(long)
        return scaled(toWidth: Int((Double(width) * scale).rounded()), height: Int((Double(height) * scale).rounded()))
    }

    /// The pixel that shows a world point, or nil when the camera does not see it.
    func pixel(of point: SIMD3<Float>, pose: simd_float4x4) -> (x: Int, y: Int)? {
        let local = pose.inverse * SIMD4<Float>(point, 1)
        guard local.z < -0.05 else { return nil }
        let x = fx * Double(local.x / -local.z) + cx
        let y = fy * Double(-local.y / -local.z) + cy
        guard x >= 0, y >= 0, x < Double(width), y < Double(height) else { return nil }
        return (Int(x), Int(y))
    }
}

/// `transforms.json`, a Nerfstudio dataset. Intrinsics are per frame because autofocus changes them.
struct NerfstudioTransforms: Codable, Equatable {
    struct Frame: Codable, Equatable {
        let file_path: String
        /// Camera-to-world as rows. ARKit's camera axes (x right, y up, z back) are already Nerfstudio's.
        let transform_matrix: [[Double]]
        let fl_x: Double, fl_y: Double, cx: Double, cy: Double
        let w: Int, h: Int

        init(filePath: String, pose: simd_float4x4, intrinsics: CameraIntrinsics) {
            file_path = filePath
            transform_matrix = (0..<4).map { row in (0..<4).map { column in Double(pose[column][row]) } }
            fl_x = intrinsics.fx
            fl_y = intrinsics.fy
            cx = intrinsics.cx
            cy = intrinsics.cy
            w = intrinsics.width
            h = intrinsics.height
        }
    }

    /// OPENCV without distortion terms, which means no distortion.
    let camera_model: String
    let ply_file_path: String?
    let frames: [Frame]

    init(frames: [Frame], hasPoints: Bool) {
        camera_model = "OPENCV"
        ply_file_path = hasPoints ? CaptureFiles.points : nil
        self.frames = frames
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

struct SeedPoint: Equatable {
    let position: SIMD3<Float>
    let color: SIMD3<UInt8>
}

/// Coloured points with at most one per voxel. The first point in a voxel stays.
struct SeedCloud {
    static let voxelSize: Float = 0.02
    /// Per room, so a large first room leaves space for the next one.
    static let maxPoints = 250_000
    /// Rejects wild positions and keeps the voxel number inside `Int32`.
    private static let maxCell: Float = 1_000_000

    private(set) var points: [SeedPoint] = []
    private var occupied = Set<SIMD3<Int32>>()
    private let limit: Int

    init(limit: Int = SeedCloud.maxPoints) { self.limit = limit }

    mutating func insert(_ point: SeedPoint) {
        guard points.count < limit else { return }
        let cell = (point.position / Self.voxelSize).rounded(.down)
        // False for NaN as well.
        guard abs(cell.x) < Self.maxCell, abs(cell.y) < Self.maxCell, abs(cell.z) < Self.maxCell else { return }
        guard occupied.insert(SIMD3<Int32>(cell)).inserted else { return }
        points.append(point)
    }

    /// Binary little-endian PLY with float positions and 8-bit colours.
    static func ply(_ points: [SeedPoint]) -> Data {
        let header = """
        ply
        format binary_little_endian 1.0
        element vertex \(points.count)
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header

        """
        var data = Data(header.utf8)
        data.reserveCapacity(data.count + points.count * 15)
        for point in points {
            for axis in 0..<3 {
                withUnsafeBytes(of: point.position[axis].bitPattern.littleEndian) { data.append(contentsOf: $0) }
            }
            data.append(contentsOf: [point.color.x, point.color.y, point.color.z])
        }
        return data
    }
}

/// A copy of one LiDAR depth map: metres along the camera's viewing axis, row by row.
struct DepthGrid {
    static let step = 4
    static let range: ClosedRange<Float> = 0.2...5
    /// `ARConfidenceLevel.high`.
    static let minConfidence: UInt8 = 2

    let width: Int, height: Int
    let depth: [Float]
    /// Empty when ARKit gave no confidence map. Then no point is used.
    let confidence: [UInt8]

    struct Sample {
        let position: SIMD3<Float>
        /// The image pixel that shows this point.
        let x: Int, y: Int
    }

    /// World points of the confident samples on a coarse grid.
    func unproject(intrinsics: CameraIntrinsics, pose: simd_float4x4) -> [Sample] {
        guard depth.count == width * height, confidence.count == depth.count else { return [] }
        let local = intrinsics.scaled(toWidth: width, height: height)
        var result: [Sample] = []
        for v in stride(from: Self.step / 2, to: height, by: Self.step) {
            for u in stride(from: Self.step / 2, to: width, by: Self.step) {
                let index = v * width + u
                let d = depth[index]
                guard confidence[index] >= Self.minConfidence, Self.range.contains(d) else { continue }
                let x = Float((Double(u) + 0.5 - local.cx) / local.fx)
                let y = Float((Double(v) + 0.5 - local.cy) / local.fy)
                let world = pose * SIMD4<Float>(x * d, -y * d, -d, 1)
                result.append(Sample(
                    position: SIMD3(world.x, world.y, world.z),
                    x: (2 * u + 1) * intrinsics.width / (2 * width),
                    y: (2 * v + 1) * intrinsics.height / (2 * height)
                ))
            }
        }
        return result
    }
}
