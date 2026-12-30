import ARKit
import CryptoKit
import SwiftUI

struct WalkGuide: Decodable, Sendable {
    struct Target: Decodable, Sendable {
        let label: String
        let stand, aim: SIMD3<Float>
        let angles: Int

        var tilt: Int {
            let ray = aim - stand
            return Int((atan2(ray.y, hypot(ray.x, ray.z)) * 180 / .pi).rounded())
        }

        func cue(camera: simd_float4x4) -> (String, Bool) {
            let c = camera.columns
            let position = SIMD3(c.3.x, c.3.y, c.3.z)
            let forward = SIMD3(-c.2.x, -c.2.y, -c.2.z)
            let offset = stand - position
            let distance = hypot(offset.x, offset.z)
            let ray = aim - position
            guard hypot(forward.x, forward.z) > 0.1 else { return ("Level your phone first.", false) }
            func turn(_ to: SIMD3<Float>) -> Int {
                let angle = atan2(forward.x * to.z - forward.z * to.x, forward.x * to.x + forward.z * to.z)
                return Int((angle * 180 / .pi).rounded())
            }
            if distance > 0.35 {
                let angle = turn(offset)
                let way = abs(angle) < 12 ? "ahead" : "\(abs(angle))° \(angle > 0 ? "right" : "left")"
                return (String(format: "Scan point %.1f m · %@", distance, way), false)
            }
            if abs(offset.y) > 0.16 {
                return ("\(offset.y > 0 ? "Raise" : "Lower") phone \(Int(abs(offset.y) * 100)) cm", false)
            }
            let angle = turn(ray)
            if abs(angle) > 12 { return ("Turn \(abs(angle))° \(angle > 0 ? "right" : "left")", false) }
            let pitch = atan2(ray.y, hypot(ray.x, ray.z)) - asin(min(1, max(-1, forward.y)))
            let degrees = Int((pitch * 180 / .pi).rounded())
            if abs(degrees) > 10 { return ("Tilt \(abs(degrees))° \(degrees > 0 ? "up" : "down")", false) }
            return ("On target · Pan slowly for overlap", true)
        }
    }

    let format, source, primary, worldHash: String
    let floor: Float
    let targets: [Target]
    let roomFromMap: [Float]

    var valid: Bool {
        format == "sjel-walk/1" && abs(floor) < 1000 && roomFromMap.count == 16 &&
            roomFromMap.allSatisfy { $0.isFinite && abs($0) < 1000 } &&
            targets.allSatisfy { simd_length($0.stand - $0.aim) > 0.1 && simd_length($0.stand) < 1000 && simd_length($0.aim) < 1000 }
    }

    struct Info: Sendable {
        var guide: WalkGuide?
        var message: String?
    }

    static func load(root: URL, scans: [SavedRoomScan]) -> Info {
        (try? Vault.withAccess(root: root) { _ in
            var info = Info()
            var foundGuide = false
            for scan in scans {
                let folder = scan.folderURL
                if info.message == nil, FileManager.default.fileExists(atPath: folder.appending(path: "walk-request.json").path) {
                    struct Status: Decodable { let state: String }
                    let data = try? Data(contentsOf: folder.appending(path: "walk-status.json"))
                    let state = data.flatMap { try? JSONDecoder().decode(Status.self, from: $0) }?.state
                    info.message = switch state {
                    case "synced": "Apartment updated. Open Rooms in 3D."
                    case "review": "The Mac could not verify this walk. Check the scan in Mac Rooms."
                    case "retry": "The Mac will retry the update. Keep this iPhone nearby."
                    case "sync": "Merged on Mac. Waiting to sync the 3D view."
                    case "working": "Your Mac is updating the apartment."
                    default: "Waiting for your Mac. Connect and unlock this iPhone."
                    }
                }
                if !foundGuide, let bytes = try? Data(contentsOf: folder.appending(path: "walk-guide.json")),
                   let g = try? JSONDecoder().decode(Self.self, from: bytes), g.valid, g.source == scan.stamp,
                   scans.contains(where: { $0.stamp == g.primary }) {
                    foundGuide = true
                    if !g.targets.isEmpty { info.guide = g }
                }
            }
            return info
        }) ?? Info()
    }

    func request(files: VaultFiles, folder: String, photos: Int) throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "format": format, "primary": primary, "source": source, "worldHash": worldHash, "photos": photos
        ])
        try files.withAccess { root in
            let url = root.appending(path: folder).appending(path: "walk-request.json")
            try VaultFiles.coordinatedWrite(to: url) { try payload.write(to: $0, options: .atomic) }
        }
    }
}

@MainActor @Observable
final class GuidedWalk {
    let guide: WalkGuide
    let map: ARWorldMap
    let anchorID: UUID
    let roomFromMap: simd_float4x4
    var index: Int
    var instruction = "Find a familiar corner. Move slowly until the map matches."
    var captured: [Int: Set<Int>] = [:]
    var aligned = false
    var current: WalkGuide.Target { guide.targets[index] }
    var finished: Set<Int> { captured.values.reduce(into: Set<Int>()) { $0.formUnion($1) } }

    init(guide: WalkGuide, map: ARWorldMap, start: Int) {
        self.guide = guide
        self.index = start
        let anchor = ARAnchor(transform: matrix_identity_float4x4)
        map.anchors.append(anchor)
        anchorID = anchor.identifier
        self.map = map
        let m = guide.roomFromMap
        func column(_ i: Int) -> SIMD4<Float> { SIMD4(m[i], m[i+1], m[i+2], m[i+3]) }
        roomFromMap = simd_float4x4(columns: (column(0), column(4), column(8), column(12)))
    }

    // The recorder and RoomPlan both save session coordinates. A shifted map would move only the cue.
    nonisolated static func sameOrigin(_ transform: simd_float4x4) -> Bool {
        (0..<4).allSatisfy { simd_length(transform[$0] - matrix_identity_float4x4[$0]) < 0.01 }
    }

    func match(_ frame: ARFrame) -> Int? {
        guard case .normal = frame.camera.trackingState,
              let origin = frame.anchors.first(where: { $0.identifier == anchorID }),
              Self.sameOrigin(origin.transform) else {
            aligned = false
            instruction = "Find a familiar corner. Move slowly until the map matches."
            return nil
        }
        let camera = roomFromMap * frame.camera.transform
        guard (0..<4).allSatisfy({ simd_length(camera[$0]) < 1000 }) else { aligned = false; return nil }
        aligned = true
        let (text, onTarget) = current.cue(camera: camera)
        if instruction != text { instruction = text }
        return onTarget ? index : nil
    }
}

struct GuidedWalkStart: View {
    let flat: String
    let guide: WalkGuide
    let start: Int
    @Environment(Vault.self) private var vault
    @State private var session: GuidedWalk?
    @State private var failed = false

    var body: some View {
        Group {
            if let session {
                RoomScanView(flat: flat, apartmentWalk: true, walk: session)
            } else if failed {
                ContentUnavailableView("AR map unavailable", systemImage: "icloud.slash",
                    description: Text("Wait for the original scan to download from iCloud. Then reopen the guide."))
            } else {
                ProgressView("Opening AR map…")
            }
        }
        .task {
            guard session == nil, let root = vault.root else { return }
            let name = guide.primary, hash = guide.worldHash, flatName = flat
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard !name.contains("/"), !name.hasPrefix(".") else { return nil }
                return try? Vault.withAccess(root: root) { url in
                    let file = url.appending(path: "Areas/Housing/\(flatName)/Scans/\(name)/worldmap.arworldmap")
                    let bytes = try Data(contentsOf: file)
                    guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == hash else { return nil }
                    return bytes
                }
            }.value
            guard let data, let map = try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data) else {
                failed = true
                return
            }
            session = GuidedWalk(guide: guide, map: map, start: start)
        }
    }
}

struct WalkDirections: View {
    let target: WalkGuide.Target
    let floor: Float
    var body: some View {
        let height = Int(((target.stand.y - floor) * 100).rounded())
        let tilt = target.tilt
        Text("\(target.label.capitalized) · \(height) cm high · \(abs(tilt))° \(tilt >= 0 ? "up" : "down")")
            .font(.subheadline.weight(.semibold))
    }
}
