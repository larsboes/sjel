import Foundation
import RoomsKit
import simd

/// One recorded room walk on this Mac: `Captures/Rooms/<flat>/<stamp>/`.
struct RoomCapture: Identifiable, Sendable, Equatable {
    let flat: String
    let stamp: String
    let folder: URL
    let frameCount: Int?
    let hasDepth: Bool
    let splat: RoomSplat?
    /// Set when a manifest is missing or cannot be read.
    let problem: String?

    var id: String { "\(flat)/\(stamp)" }

    var state: String {
        if let problem { return problem }
        guard let splat else { return "Recorded, not trained" }
        let quality = splat.manifest.held_out_psnr.map { String(format: " · %.1f dB on unseen views", $0) } ?? ""
        return "Trained · \(splat.manifest.splat_count.formatted()) splats\(quality)"
    }
}

struct RoomSplat: Sendable, Equatable, Hashable {
    let url: URL
    /// A new training run replaces the file. The date makes the viewer load it again.
    let modified: Date
    let manifest: RoomSplatManifest

    static func == (a: Self, b: Self) -> Bool { a.url == b.url && a.modified == b.modified }
    func hash(into hasher: inout Hasher) {
        hasher.combine(url)
        hasher.combine(modified)
    }
}

enum RoomCaptureStore {
    static let defaultRoot = URL.applicationSupportDirectory.appending(path: CaptureFiles.macRoot)

    static func readAll(root: URL = defaultRoot) -> [RoomCapture] {
        let rooms = root.appending(path: CaptureFiles.rooms)
        return folders(in: rooms).flatMap { flat in folders(in: flat).map { read($0, flat: flat.lastPathComponent) } }
            .sorted { ($0.stamp, $0.flat) > ($1.stamp, $1.flat) }
    }

    private static func read(_ folder: URL, flat: String) -> RoomCapture {
        let stamp = folder.lastPathComponent
        var problem: String?
        var capture: RoomCaptureManifest?
        do {
            capture = try decode(RoomCaptureManifest.self, folder.appending(path: CaptureFiles.captureManifest))
            if capture == nil { problem = "Incomplete: capture.json is missing" }
        } catch { problem = error.localizedDescription }

        var splat: RoomSplat?
        let file = folder.appending(path: CaptureFiles.splat)
        do {
            if let manifest = try decode(RoomSplatManifest.self, folder.appending(path: CaptureFiles.splatManifest)) {
                if manifest.flat != flat || manifest.stamp != stamp {
                    problem = "splat.json belongs to \(manifest.flat)/\(manifest.stamp)"
                } else if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                    splat = RoomSplat(url: file, modified: modified, manifest: manifest)
                } else {
                    problem = "splat.ply is missing"
                }
            }
        } catch { problem = error.localizedDescription }
        return RoomCapture(flat: flat, stamp: stamp, folder: folder, frameCount: capture?.frame_count,
                           hasDepth: capture?.has_depth ?? false, splat: splat, problem: problem)
    }

    /// Nil when the file does not exist.
    static func decode<T: Decodable>(_ type: T.Type, _ url: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch let error as ScanFormatError {
            throw error
        } catch {
            throw ScanFormatError("\(url.lastPathComponent) is not readable.")
        }
    }

    static func folders(in parent: URL) -> [URL] {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }
}

extension RoomSplat {
    private struct Photos: Decodable {
        struct Frame: Decodable {
            let transform_matrix: [[Float]]
        }
        let frames: [Frame]
    }

    /// Match the web viewer's choice in send-scans. The splat is sharpest near its training photos.
    @concurrent
    func startCamera(modelURL: URL) async -> WalkCamera? {
        let folder = url.deletingLastPathComponent()
        guard let capture = try? RoomCaptureStore.decode(RoomCaptureManifest.self, folder.appending(path: CaptureFiles.captureManifest)),
              capture.flat == manifest.flat, capture.stamp == manifest.stamp,
              let photos = try? RoomCaptureStore.decode(Photos.self, folder.appending(path: CaptureFiles.transforms)) else { return nil }

        // The room transform stores columns. Each photo stores rows and looks along negative z.
        let m = capture.room_from_capture.map(Float.init)
        let room = simd_float4x4(columns: (SIMD4(m[0..<4]), SIMD4(m[4..<8]), SIMD4(m[8..<12]), SIMD4(m[12..<16])))
        let cameras = photos.frames.compactMap { frame -> WalkCamera? in
            let rows = frame.transform_matrix
            guard rows.count == 4, rows.allSatisfy({ $0.count == 4 }) else { return nil }
            let eye = room * SIMD4(rows[0][3], rows[1][3], rows[2][3], 1)
            let back = room * SIMD4(rows[0][2], rows[1][2], rows[2][2], 0)
            let direction = simd_normalize(-SIMD3(back.x, back.y, back.z))
            guard eye.x.isFinite, eye.y.isFinite, eye.z.isFinite, direction.y.isFinite else { return nil }
            var camera = WalkCamera()
            camera.position = SIMD3(eye.x, eye.y, eye.z)
            camera.yaw = atan2(-direction.x, -direction.z)
            camera.pitch = asin(direction.y)
            return camera
        }
        guard !cameras.isEmpty else { return nil }
        let plan = RoomGeometry.read(from: modelURL.deletingLastPathComponent())
        var start: WalkCamera?
        var best = (-1, -1)
        for camera in cameras where abs(camera.forward.y) < 0.45 {
            if Task.isCancelled { return nil }
            let seen = plan.map { camera.visibleFurniture(in: $0) } ?? 0
            guard seen >= best.0 else { continue }
            let forward = camera.forward
            let nearby = cameras.count {
                simd_distance(camera.position, $0.position) < 1.2 && simd_dot(forward, $0.forward) > 0.77
            }
            if (seen, nearby) > best {
                best = (seen, nearby)
                start = camera
            }
        }
        return start
    }
}

private extension WalkCamera {
    func visibleFurniture(in plan: RoomGeometry) -> Int {
        let eye = SIMD2(Double(position.x), Double(position.z))
        let ahead = simd_normalize(SIMD2(Double(forward.x), Double(forward.z)))
        func side(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ point: SIMD2<Double>) -> Double {
            (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
        }
        return plan.detectedObjects.values.count { object in
            let line = SIMD2(object.center.x, object.center.z) - eye
            let distance = simd_length(line)
            guard distance >= 1, simd_dot(line, ahead) >= cos(35 * Double.pi / 180) * distance else { return false }
            // Stop short of the centre so a wall behind the furniture does not hide it.
            let end = eye + line * (1 - 0.3 / distance)
            return !plan.wallSegments.contains { wall in
                let a = SIMD2(wall.x1, wall.z1), b = SIMD2(wall.x2, wall.z2)
                return side(eye, end, a) * side(eye, end, b) < 0 && side(a, b, eye) * side(a, b, end) < 0
            }
        }
    }
}
