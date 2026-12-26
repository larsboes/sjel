import Foundation
import Spatial

/// A piece of furniture from above, in metres. `turn` is in degrees, clockwise with z to the bottom, as in `web/src/routes/rooms/plan.ts`.
/// `web/test/phone/plan-cases.json` tests both.
struct FloorBox {
    /// Touching is fine. This much is an overlap.
    static let slack = 0.03

    var x, z, width, depth, turn: Double

    /// The corners in order, each side `inset` closer to the middle.
    func corners(inset: Double = 0) -> [SIMD2<Double>] {
        let w = max(0, width / 2 - inset), d = max(0, depth / 2 - inset)
        let c = cos(turn * .pi / 180), s = sin(turn * .pi / 180)
        return [(-w, -d), (w, -d), (w, d), (-w, d)].map { SIMD2(x + $0 * c - $1 * s, z + $0 * s + $1 * c) }
    }

    /// Two boxes overlap when no side of either one separates them.
    func overlaps(_ other: FloorBox) -> Bool {
        let a = corners(inset: Self.slack), b = other.corners(inset: Self.slack)
        return [a, b].allSatisfy { shape in
            (0..<2).allSatisfy { i in
                let side = shape[i + 1] - shape[i], axis = SIMD2(side.y, -side.x)
                let own = a.map { ($0 * axis).sum() }, others = b.map { ($0 * axis).sum() }
                return own.min()! < others.max()! && others.min()! < own.max()!
            }
        }
    }

    func distance(toX px: Double, z pz: Double) -> Double {
        let c = cos(turn * .pi / 180), s = sin(turn * .pi / 180), dx = px - x, dz = pz - z
        return hypot(max(0, abs(dx * c + dz * s) - width / 2), max(0, abs(dz * c - dx * s) - depth / 2))
    }
}

extension FloorBox {
    /// A positive angle around the y axis turns counterclockwise from above.
    init(center: Point3D, extents: Size3D, yawDegrees: Double) {
        self.init(x: center.x, z: center.z, width: extents.width, depth: extents.depth, turn: -yawDegrees)
    }

    init(_ preview: PlacementPreviewBox) { self.init(center: preview.center, extents: preview.extents, yawDegrees: preview.yawDegrees) }

    init(_ volume: DetectedObjectVolume) {
        self.init(center: volume.center, extents: volume.extents, yawDegrees: Double(OwnItemPose.yaw(of: volume)) * 180 / .pi)
    }
}
