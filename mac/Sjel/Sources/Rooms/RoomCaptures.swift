import Foundation
import RoomsKit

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
