import Foundation
import RoomPlan
import simd

/// The rigid transform from capture coordinates to a built structure.
///
/// `StructureBuilder` can move each room on its own, but `capture.json` holds one transform. The solver
/// matches walls, openings and objects by identifier and takes the transform that most of them agree on.
/// It turns only around the vertical axis: ARKit and RoomPlan both keep y up.
struct RoomAlignment: Equatable {
    /// Elements that land closer than this agree with the transform, in metres.
    static let tolerance: Double = 0.05

    let transform: simd_double4x4
    let matched: Int
    let agreeing: Int
    /// How far the shared transform puts the worst room from its own best fit, in metres.
    let worstRoomOffset: Double
    /// `RoomCaptureManifest.alignment_error_m`. Unlike `worstRoomOffset`, it counts elements that the builder reshaped.
    let worstElementOffset: Double

    var fitsAllRooms: Bool { worstRoomOffset <= Self.tolerance }
    /// Column-major, as `RoomCaptureManifest.room_from_capture` wants it.
    var columnMajor: [Double] {
        (0..<4).flatMap { column in (0..<4).map { transform[column][$0] } }
    }

    /// - Parameters:
    ///   - rooms: element transforms by identifier, one dictionary per room of this session.
    ///   - structure: element transforms by identifier in the built structure.
    /// - Returns: nil when no identifier matches.
    static func solve(rooms: [[UUID: simd_float4x4]], structure: [UUID: simd_float4x4]) -> RoomAlignment? {
        let pairsByRoom = rooms.map { room in
            // Sorted, so the same scan always gives the same transform.
            room.keys.sorted { $0.uuidString < $1.uuidString }.compactMap { id -> Pair? in
                guard let from = room[id], let to = structure[id] else { return nil }
                return Pair(from: from, to: to)
            }
        }
        let all = pairsByRoom.flatMap { $0 }
        guard let shared = consensus(all) else { return nil }
        var worst = 0.0
        for pairs in pairsByRoom {
            guard let own = consensus(pairs) else { continue }
            for pair in pairs where own.residual(pair) <= tolerance {
                worst = max(worst, simd_distance(own.apply(pair.a), shared.apply(pair.a)))
            }
        }
        return RoomAlignment(
            transform: shared.matrix,
            matched: all.count,
            agreeing: all.filter { shared.residual($0) <= tolerance }.count,
            worstRoomOffset: worst,
            worstElementOffset: all.map(shared.residual).max() ?? 0
        )
    }

    private struct Pair {
        let from: simd_double4x4, to: simd_double4x4

        init(from: simd_float4x4, to: simd_float4x4) {
            func double(_ m: simd_float4x4) -> simd_double4x4 {
                simd_double4x4(columns: (
                    SIMD4(m.columns.0), SIMD4(m.columns.1), SIMD4(m.columns.2), SIMD4(m.columns.3)
                ))
            }
            self.from = double(from)
            self.to = double(to)
        }

        var a: SIMD3<Double> { SIMD3(from.columns.3.x, from.columns.3.y, from.columns.3.z) }
        var b: SIMD3<Double> { SIMD3(to.columns.3.x, to.columns.3.y, to.columns.3.z) }
    }

    /// A turn around y, then a shift.
    private struct Move {
        var yaw = 0.0
        var shift = SIMD3<Double>.zero

        init() {}
        init(yaw: Double, taking a: SIMD3<Double>, to b: SIMD3<Double>) {
            self.yaw = yaw
            shift = b - Move.turn(a, yaw)
        }

        static func turn(_ p: SIMD3<Double>, _ yaw: Double) -> SIMD3<Double> {
            SIMD3(cos(yaw) * p.x + sin(yaw) * p.z, p.y, -sin(yaw) * p.x + cos(yaw) * p.z)
        }
        func apply(_ p: SIMD3<Double>) -> SIMD3<Double> { Move.turn(p, yaw) + shift }
        func residual(_ pair: Pair) -> Double { simd_distance(apply(pair.a), pair.b) }
        var matrix: simd_double4x4 {
            simd_double4x4(columns: (
                SIMD4(cos(yaw), 0, -sin(yaw), 0),
                SIMD4(0, 1, 0, 0),
                SIMD4(sin(yaw), 0, cos(yaw), 0),
                SIMD4(shift, 1)
            ))
        }
    }

    private static func consensus(_ pairs: [Pair]) -> Move? {
        guard !pairs.isEmpty else { return nil }
        var candidates = [Move()]
        if let fit = leastSquares(pairs) { candidates.append(fit) }
        for pair in pairs {
            let r = pair.to * pair.from.inverse
            let yaw = atan2(r.columns.2.x - r.columns.0.z, r.columns.0.x + r.columns.2.z)
            // A rebuilt wall can face the other way, so try the half turn too.
            candidates.append(Move(yaw: yaw, taking: pair.a, to: pair.b))
            candidates.append(Move(yaw: yaw + .pi, taking: pair.a, to: pair.b))
        }
        var best = Move()
        var bestCount = -1
        var bestError = Double.infinity
        func consider(_ move: Move) {
            let errors = pairs.map(move.residual).filter { $0 <= tolerance }
            let error = errors.isEmpty ? Double.infinity : errors.reduce(0, +) / Double(errors.count)
            if errors.count > bestCount || (errors.count == bestCount && error < bestError) {
                best = move
                bestCount = errors.count
                bestError = error
            }
        }
        for candidate in candidates {
            consider(candidate)
            // One element's own angle is noisy. Refit to everything that agrees with it.
            if let refined = leastSquares(pairs.filter { candidate.residual($0) <= tolerance }) { consider(refined) }
        }
        return best
    }

    /// Nil when the points are too close together to give an angle.
    private static func leastSquares(_ pairs: [Pair]) -> Move? {
        guard pairs.count >= 2 else { return nil }
        let count = Double(pairs.count)
        let centerA = pairs.reduce(SIMD3<Double>.zero) { $0 + $1.a } / count
        let centerB = pairs.reduce(SIMD3<Double>.zero) { $0 + $1.b } / count
        var dot = 0.0, cross = 0.0, spread = 0.0
        for pair in pairs {
            let a = pair.a - centerA, b = pair.b - centerB
            dot += a.x * b.x + a.z * b.z
            cross += a.z * b.x - a.x * b.z
            spread += a.x * a.x + a.z * a.z
        }
        guard spread > 0.25 else { return nil }
        return Move(yaw: atan2(cross, dot), taking: centerA, to: centerB)
    }
}

extension RoomAlignment {
    static func solve(rooms: [CapturedRoom], structure: CapturedStructure) -> RoomAlignment? {
        // The top-level lists are what the saved model shows. The rooms only fill in missing identifiers.
        var target = elements(
            surfaces: structure.walls + structure.doors + structure.windows + structure.openings,
            objects: structure.objects
        )
        for room in structure.rooms {
            target.merge(elements(of: room)) { shown, _ in shown }
        }
        return solve(rooms: rooms.map(elements(of:)), structure: target)
    }

    private static func elements(of room: CapturedRoom) -> [UUID: simd_float4x4] {
        elements(surfaces: room.walls + room.doors + room.windows + room.openings, objects: room.objects)
    }

    private static func elements(surfaces: [CapturedRoom.Surface], objects: [CapturedRoom.Object]) -> [UUID: simd_float4x4] {
        let pairs = surfaces.map { ($0.identifier, $0.transform) } + objects.map { ($0.identifier, $0.transform) }
        return Dictionary(pairs) { first, _ in first }
    }
}
