import Foundation
#if canImport(RoomsKit)
import RoomsKit
#endif
import Spatial
import simd

/// A 2D architectural segment (wall, door, or window) projected onto the horizontal XZ floor plane in metres.
struct FloorPlanSegment: Identifiable, Sendable, Equatable {
    enum Kind: String, Sendable, Equatable {
        case wall
        case door
        case window
    }

    let id: String
    let kind: Kind
    let x1: Double
    let z1: Double
    let x2: Double
    let z2: Double

    var centerX: Double { (x1 + x2) / 2.0 }
    var centerZ: Double { (z1 + z2) / 2.0 }
    var lengthM: Double { hypot(x2 - x1, z2 - z1) }
    var lengthCM: Int { Int((lengthM * 100.0).rounded()) }
}

/// 3D pose and size of a detected RoomPlan object in room coordinates (metres).
struct DetectedObjectVolume: Sendable, Equatable {
    let sourceID: String
    let center: Point3D
    let extents: Size3D
    let pose: Pose3D

    var boundingRect: Rect3D {
        Rect3D(center: center, size: extents)
    }
}

/// Evaluates whether vault furniture items fit inside a RoomPlan scan with comfortable walking clearance.
/// Reads wall, door, and optional object geometry from `structure.json` or `room.json` when available,
/// without modifying any vault files.
struct RoomGeometry: Sendable, Equatable {
    /// Approximate clear interior span along the longer and shorter horizontal axes in centimetres.
    let widthCM: Int
    let depthCM: Int
    let doorCount: Int
    let wallCount: Int
    /// Exact 3D interior bounding volume in metres (X width, Y height, Z depth) in RoomPlan coordinates.
    let bounds: Rect3D
    /// Optional 3D poses for detected furniture objects, keyed by RoomPlan object UUID (`source_id`).
    let detectedObjects: [String: DetectedObjectVolume]
    /// 2D floor-plan segments projected onto the XZ plane (metres).
    let wallSegments: [FloorPlanSegment]
    let doorSegments: [FloorPlanSegment]
    let windowSegments: [FloorPlanSegment]

    init(
        widthCM: Int,
        depthCM: Int,
        doorCount: Int,
        wallCount: Int,
        heightCM: Int = 250,
        bounds: Rect3D? = nil,
        detectedObjects: [String: DetectedObjectVolume] = [:],
        wallSegments: [FloorPlanSegment] = [],
        doorSegments: [FloorPlanSegment] = [],
        windowSegments: [FloorPlanSegment] = []
    ) {
        self.widthCM = widthCM
        self.depthCM = depthCM
        self.doorCount = doorCount
        self.wallCount = wallCount
        self.detectedObjects = detectedObjects
        self.wallSegments = wallSegments
        self.doorSegments = doorSegments
        self.windowSegments = windowSegments
        if let bounds {
            self.bounds = bounds
        } else {
            let size = Size3D(
                width: Double(max(widthCM, 0)) / 100.0,
                height: Double(max(heightCM, 1)) / 100.0,
                depth: Double(max(depthCM, 0)) / 100.0
            )
            self.bounds = Rect3D(
                origin: Point3D(x: -size.width / 2.0, y: 0, z: -size.depth / 2.0),
                size: size
            )
        }
    }

    /// 3D bounding size in metres.
    var size3D: Size3D { bounds.size }

    /// Approximate clear ceiling height in centimetres.
    var heightCM: Int { Int((bounds.size.height * 100.0).rounded()) }

    var areaSqM: Double {
        Double(widthCM * depthCM) / 10_000.0
    }

    /// Approximate 3D interior bounding volume in cubic metres.
    var volumeCuM: Double {
        bounds.size.width * bounds.size.height * bounds.size.depth
    }

    /// Returns the scanned 3D volume for a detected furniture object if its transform was recorded
    /// in `structure.json` / `room.json`, otherwise a floor-aligned fallback centered in the room.
    func highlightBox(for object: ScanObject) -> DetectedObjectVolume {
        if let sourceID = object.source_id, let exact = detectedObjects[sourceID] {
            return exact
        }
        let extents = Size3D(
            width: max(object.dimensions_m.count > 0 ? object.dimensions_m[0] : 0.4, 0.05),
            height: max(object.dimensions_m.count > 1 ? object.dimensions_m[1] : 0.4, 0.05),
            depth: max(object.dimensions_m.count > 2 ? object.dimensions_m[2] : 0.4, 0.05)
        )
        let center = Point3D(
            x: bounds.center.x,
            y: bounds.min.y + extents.height / 2.0,
            z: bounds.center.z
        )
        return DetectedObjectVolume(
            sourceID: object.source_id ?? object.id,
            center: center,
            extents: extents,
            pose: Pose3D(position: center, rotation: .identity)
        )
    }

    static func read(from scanFolder: URL) -> RoomGeometry? {
        for filename in ["structure.json", "room.json"] {
            let jsonURL = scanFolder.appending(path: filename)
            guard let values = try? jsonURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink == false,
                  let data = try? Data(contentsOf: jsonURL, options: .mappedIfSafe) else {
                continue
            }
            if let geometry = decodeSummaryAndGeometry(from: data).geometry {
                return geometry
            }
        }
        return nil
    }

    /// Decodes both `RoomSummary` and `RoomGeometry` in a single pass over `structure.json` / `room.json` data.
    static func decodeSummaryAndGeometry(from data: Data) -> (summary: RoomSummary?, geometry: RoomGeometry?) {
        guard let decoded = try? JSONDecoder().decode(StructureOrRoomRaw.self, from: data) else {
            return (nil, nil)
        }
        return (decoded.summary, from(raw: decoded.flattened))
    }

    static func from(raw: CapturedRoomRaw) -> RoomGeometry? {
        var minX = Double.infinity
        var maxX = -Double.infinity
        var minY = Double.infinity
        var maxY = -Double.infinity
        var minZ = Double.infinity
        var maxZ = -Double.infinity
        var foundCorner = false

        for wall in raw.walls {
            guard wall.transform.count == 16 else { continue }
            let tx = wall.transform[12]
            let ty = wall.transform[13]
            let tz = wall.transform[14]
            let halfLen = (wall.dimensions.first ?? 0) / 2.0
            let halfHeight = (wall.dimensions.count > 1 && wall.dimensions[1] > 0 ? wall.dimensions[1] : 2.5) / 2.0
            let rx = wall.transform[0]
            let ry = wall.transform[1]
            let rz = wall.transform[2]
            let ux = wall.transform[4]
            let uy = wall.transform[5]
            let uz = wall.transform[6]

            for sx in [-1.0, 1.0] {
                for sy in [-1.0, 1.0] {
                    let px = tx + rx * halfLen * sx + ux * halfHeight * sy
                    let py = ty + ry * halfLen * sx + uy * halfHeight * sy
                    let pz = tz + rz * halfLen * sx + uz * halfHeight * sy
                    guard px.isFinite, py.isFinite, pz.isFinite else { continue }
                    minX = min(minX, px)
                    maxX = max(maxX, px)
                    minY = min(minY, py)
                    maxY = max(maxY, py)
                    minZ = min(minZ, pz)
                    maxZ = max(maxZ, pz)
                    foundCorner = true
                }
            }
        }

        guard foundCorner else { return nil }
        let spanX = maxX - minX
        let spanY = max(maxY - minY, 0.5)
        let spanZ = maxZ - minZ
        let widthXCM = Int((spanX * 100.0).rounded())
        let depthZCM = Int((spanZ * 100.0).rounded())
        guard widthXCM >= 50, depthZCM >= 50 else { return nil }

        let bounds = Rect3D(
            origin: Point3D(x: minX, y: minY, z: minZ),
            size: Size3D(width: spanX, height: spanY, depth: spanZ)
        )

        var objectsByID: [String: DetectedObjectVolume] = [:]
        for object in raw.objects ?? [] {
            guard let id = object.identifier, !id.isEmpty,
                  object.dimensions.count >= 3,
                  object.transform.count == 16,
                  let pose = Self.pose3D(from: object.transform) else { continue }
            let extents = Size3D(
                width: max(object.dimensions[0], 0.05),
                height: max(object.dimensions[1], 0.05),
                depth: max(object.dimensions[2], 0.05)
            )
            objectsByID[id] = DetectedObjectVolume(
                sourceID: id,
                center: pose.position,
                extents: extents,
                pose: pose
            )
        }

        let wallSegs = extractSegments(from: raw.walls, kind: .wall)
        let doorSegs = extractSegments(from: raw.doors, kind: .door)
        let windowSegs = extractSegments(from: raw.windows ?? [], kind: .window)

        return RoomGeometry(
            widthCM: max(widthXCM, depthZCM),
            depthCM: min(widthXCM, depthZCM),
            doorCount: raw.doors.count,
            wallCount: raw.walls.count,
            heightCM: Int((spanY * 100.0).rounded()),
            bounds: bounds,
            detectedObjects: objectsByID,
            wallSegments: wallSegs,
            doorSegments: doorSegs,
            windowSegments: windowSegs
        )
    }

    private static func extractSegments(from surfaces: [CapturedRoomRaw.Surface], kind: FloorPlanSegment.Kind) -> [FloorPlanSegment] {
        surfaces.enumerated().compactMap { index, surface in
            guard surface.transform.count == 16 else { return nil }
            let tx = surface.transform[12]
            let tz = surface.transform[14]
            let halfLen = (surface.dimensions.first ?? 0) / 2.0
            guard halfLen > 0.01 else { return nil }
            let rx = surface.transform[0]
            let rz = surface.transform[2]
            let x1 = tx - rx * halfLen
            let z1 = tz - rz * halfLen
            let x2 = tx + rx * halfLen
            let z2 = tz + rz * halfLen
            guard x1.isFinite, z1.isFinite, x2.isFinite, z2.isFinite else { return nil }
            return FloorPlanSegment(id: "\(kind.rawValue)-\(index)", kind: kind, x1: x1, z1: z1, x2: x2, z2: z2)
        }
    }

    private static func pose3D(from values: [Double]) -> Pose3D? {
        guard values.count == 16, values.allSatisfy(\.isFinite) else { return nil }
        let matrix = simd_double4x4(
            SIMD4<Double>(values[0], values[1], values[2], values[3]),
            SIMD4<Double>(values[4], values[5], values[6], values[7]),
            SIMD4<Double>(values[8], values[9], values[10], values[11]),
            SIMD4<Double>(values[12], values[13], values[14], values[15])
        )
        if let exact = Pose3D(matrix) {
            return exact
        }
        // Fallback when JSON serialization introduces slight floating-point drift in rotation axes.
        let position = Point3D(x: values[12], y: values[13], z: values[14])
        let col0 = simd_normalize(SIMD3<Double>(values[0], values[1], values[2]))
        let col1 = simd_normalize(SIMD3<Double>(values[4], values[5], values[6]))
        let col2 = simd_normalize(simd_cross(col0, col1))
        let ortho1 = simd_cross(col2, col0)
        if col0.x.isFinite && ortho1.y.isFinite && col2.z.isFinite {
            let rotMatrix = simd_double3x3(col0, ortho1, col2)
            return Pose3D(position: position, rotation: Rotation3D(simd_quatd(rotMatrix)))
        }
        return Pose3D(position: position, rotation: .identity)
    }

    struct CapturedRoomRaw: Decodable {
        struct Surface: Decodable {
            let dimensions: [Double]
            let transform: [Double]

            private enum CodingKeys: String, CodingKey { case dimensions, transform }

            init(dimensions: [Double], transform: [Double]) {
                self.dimensions = dimensions
                self.transform = transform
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                dimensions = (try? c.decodeIfPresent([Double].self, forKey: .dimensions)) ?? []
                transform = (try? c.decodeIfPresent([Double].self, forKey: .transform)) ?? []
            }
        }
        struct ObjectSurface: Decodable {
            let identifier: String?
            let dimensions: [Double]
            let transform: [Double]

            private enum CodingKeys: String, CodingKey { case identifier, dimensions, transform }

            init(identifier: String?, dimensions: [Double], transform: [Double]) {
                self.identifier = identifier
                self.dimensions = dimensions
                self.transform = transform
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                identifier = try? c.decodeIfPresent(String.self, forKey: .identifier)
                dimensions = (try? c.decodeIfPresent([Double].self, forKey: .dimensions)) ?? []
                transform = (try? c.decodeIfPresent([Double].self, forKey: .transform)) ?? []
            }
        }
        let walls: [Surface]
        let doors: [Surface]
        let windows: [Surface]?
        let objects: [ObjectSurface]?

        init(walls: [Surface], doors: [Surface], windows: [Surface]? = nil, objects: [ObjectSurface]? = nil) {
            self.walls = walls
            self.doors = doors
            self.windows = windows
            self.objects = objects
        }
    }

    private struct StructureOrRoomRaw: Decodable {
        let walls: [CapturedRoomRaw.Surface]?
        let doors: [CapturedRoomRaw.Surface]?
        let windows: [CapturedRoomRaw.Surface]?
        let objects: [CapturedRoomRaw.ObjectSurface]?
        let rooms: [CapturedRoomRaw]?

        var summary: RoomSummary? {
            if let walls, let doors, let windows {
                return RoomSummary(
                    walls: walls.count,
                    doors: doors.count,
                    windows: windows.count,
                    objects: objects?.count,
                    rooms: rooms?.count
                )
            }
            if let rooms, !rooms.isEmpty, rooms.allSatisfy({ $0.windows != nil }) {
                let objectCounts = rooms.compactMap { $0.objects?.count }
                return RoomSummary(
                    walls: rooms.reduce(0) { $0 + $1.walls.count },
                    doors: rooms.reduce(0) { $0 + $1.doors.count },
                    windows: rooms.reduce(0) { $0 + ($1.windows?.count ?? 0) },
                    objects: objectCounts.isEmpty ? nil : objectCounts.reduce(0, +),
                    rooms: rooms.count
                )
            }
            return nil
        }

        var flattened: CapturedRoomRaw {
            if let walls, !walls.isEmpty {
                let nestedObjects = (rooms ?? []).flatMap { $0.objects ?? [] }
                let allObjects = (objects ?? []) + (objects == nil ? nestedObjects : [])
                let nestedWindows = (rooms ?? []).flatMap { $0.windows ?? [] }
                let allWindows = (windows ?? []) + (windows == nil ? nestedWindows : [])
                return CapturedRoomRaw(
                    walls: walls,
                    doors: doors ?? [],
                    windows: allWindows.isEmpty ? nil : allWindows,
                    objects: allObjects.isEmpty ? nil : allObjects
                )
            }
            let nested = rooms ?? []
            return CapturedRoomRaw(
                walls: nested.flatMap(\.walls),
                doors: nested.flatMap(\.doors),
                windows: nested.flatMap { $0.windows ?? [] },
                objects: nested.flatMap { $0.objects ?? [] }
            )
        }
    }
}

struct RoomFitCheck: Identifiable, Sendable, Equatable {
    enum Verdict: String, Sendable {
        case comfortable = "Comfortable fit"
        case tight = "Tight clearance"
        case doesNotFit = "Does not fit"
    }

    let id: String
    let itemName: String
    let itemWidthCM: Int
    let itemDepthCM: Int
    let itemHeightCM: Int?
    let remainingAlongLongCM: Int
    let remainingAlongShortCM: Int
    let remainingHeightCM: Int?
    let footprint3D: Size3D
    let verdict: Verdict
    let note: String

    /// Bounding volume of the item in cubic metres (0 when height is unspecified).
    var volumeCuM: Double {
        footprint3D.width * footprint3D.height * footprint3D.depth
    }

    /// Recommended minimum walking passage clearance in cm.
    static let comfortableClearanceCM = 75
    /// Recommended clearance when doors open into the room.
    static let doorClearanceCM = 90
}

/// Pure-Swift 3D placement preview box in room coordinates (metres), ready for `Room3DViewer`.
struct PlacementPreviewBox: Sendable, Equatable {
    enum Status: String, Sendable, Equatable {
        case pass
        case tight
        case blocked
    }

    let label: String
    let center: Point3D
    let extents: Size3D
    let pose: Pose3D
    let status: Status
    let rotated90Degrees: Bool
    let yawDegrees: Double
    let statusReason: String
    let fitCheck: RoomFitCheck

    /// Extents in metres after applying the optimal 0°/90° yaw orientation in room space.
    var orientedExtents: Size3D {
        rotated90Degrees
            ? Size3D(width: extents.depth, height: extents.height, depth: extents.width)
            : extents
    }

    /// Axis-aligned 3D bounding volume in room coordinates (metres).
    var boundingRect: Rect3D {
        let size = orientedExtents
        return Rect3D(
            origin: Point3D(
                x: center.x - size.width / 2.0,
                y: center.y - size.height / 2.0,
                z: center.z - size.depth / 2.0
            ),
            size: size
        )
    }
}

enum RoomClearanceEvaluator {
    /// Default height in metres used only for 3D box visualization when an item has no `height_cm`.
    static let defaultPreviewHeightM: Double = 0.75

    /// Checks whether an item (in its best 0°/90° orientation) fits inside `room`
    /// while leaving walking, door-swing, and (when provided) ceiling clearance.
    static func evaluate(item: GearItem, in room: RoomGeometry) -> RoomFitCheck? {
        guard let w = item.widthCM, let d = item.depthCM, w > 0, d > 0 else { return nil }
        return evaluate(id: item.id, name: item.name, widthCM: w, depthCM: d, heightCM: item.heightCM, in: room)
    }

    static func evaluate(
        id: String,
        name: String,
        widthCM: Int,
        depthCM: Int,
        heightCM: Int? = nil,
        in room: RoomGeometry
    ) -> RoomFitCheck {
        let heightM = heightCM.flatMap { $0 > 0 ? Double($0) / 100.0 : nil } ?? 0.0
        let footprint = Size3D(
            width: Double(widthCM) / 100.0,
            height: heightM,
            depth: Double(depthCM) / 100.0
        )
        return evaluate(id: id, name: name, footprint: footprint, in: room)
    }

    /// Evaluates exact 3D fit using `Spatial.Size3D` and `Spatial.Rect3D` in metres.
    static func evaluate(id: String, name: String, footprint: Size3D, in room: RoomGeometry) -> RoomFitCheck {
        let widthCM = Int((footprint.width * 100.0).rounded())
        let depthCM = Int((footprint.depth * 100.0).rounded())
        let itemHeightCM = footprint.height > 0 ? Int((footprint.height * 100.0).rounded()) : nil

        let roomLongM = Double(room.widthCM) / 100.0
        let roomShortM = Double(room.depthCM) / 100.0
        let itemLongM = max(footprint.width, footprint.depth)
        let itemShortM = min(footprint.width, footprint.depth)

        // Compare both 0° and 90° yaw placements as Spatial Rect3D volumes inside the room envelope.
        let roomEnvelope = Rect3D(
            origin: .zero,
            size: Size3D(width: roomLongM, height: room.bounds.size.height, depth: roomShortM)
        )
        let candidateA = Rect3D(
            origin: .zero,
            size: Size3D(width: itemLongM, height: footprint.height, depth: itemShortM)
        )
        let candidateB = Rect3D(
            origin: .zero,
            size: Size3D(width: itemShortM, height: footprint.height, depth: itemLongM)
        )

        let remA = (long: roomEnvelope.size.width - candidateA.size.width,
                    short: roomEnvelope.size.depth - candidateA.size.depth)
        let remB = (long: roomEnvelope.size.width - candidateB.size.width,
                    short: roomEnvelope.size.depth - candidateB.size.depth)
        let bestM = min(remA.long, remA.short) >= min(remB.long, remB.short) ? remA : remB

        let remainingLongCM = Int((bestM.long * 100.0).rounded())
        let remainingShortCM = Int((bestM.short * 100.0).rounded())
        let remainingHeightM: Double? = footprint.height > 0 ? (roomEnvelope.size.height - footprint.height) : nil
        let remainingHeightCM = remainingHeightM.map { Int(($0 * 100.0).rounded()) }

        let required = room.doorCount > 0 ? RoomFitCheck.doorClearanceCM : RoomFitCheck.comfortableClearanceCM
        let minClearance = min(remainingLongCM, remainingShortCM)
        let maxClearance = max(remainingLongCM, remainingShortCM)

        let verdict: RoomFitCheck.Verdict
        let note: String
        if let remH = remainingHeightCM, remH < 0, let itemHeightCM {
            verdict = .doesNotFit
            note = "Height (\(itemHeightCM) cm) exceeds scanned ceiling height (\(room.heightCM) cm)."
        } else if remainingLongCM < 0 || remainingShortCM < 0 {
            verdict = .doesNotFit
            note = "Exceeds scanned room span (\(room.widthCM) × \(room.depthCM) cm)."
        } else if minClearance >= required {
            verdict = .comfortable
            note = "Leaves \(remainingLongCM) × \(remainingShortCM) cm free (≥ \(required) cm clearance)."
        } else if maxClearance >= RoomFitCheck.comfortableClearanceCM {
            verdict = .tight
            note = "Fits against a wall, but leaves \(minClearance) cm on the narrow side (target ≥ \(required) cm)."
        } else {
            verdict = .tight
            note = "Leaves only \(remainingLongCM) × \(remainingShortCM) cm around the piece."
        }

        return RoomFitCheck(
            id: id,
            itemName: name,
            itemWidthCM: widthCM,
            itemDepthCM: depthCM,
            itemHeightCM: itemHeightCM,
            remainingAlongLongCM: remainingLongCM,
            remainingAlongShortCM: remainingShortCM,
            remainingHeightCM: remainingHeightCM,
            footprint3D: footprint,
            verdict: verdict,
            note: note
        )
    }

    /// Computes a pure-Swift `PlacementPreviewBox` in room coordinates (metres) for rendering
    /// candidate furniture inside `Room3DViewer`.
    static func placementPreview(
        for item: GearItem,
        in room: RoomGeometry,
        offsetX: Double = 0,
        offsetZ: Double = 0,
        yawDegrees: Double? = nil,
        checkObstacles: Bool = true
    ) -> PlacementPreviewBox? {
        guard let w = item.widthCM, let d = item.depthCM, w > 0, d > 0 else { return nil }
        return placementPreview(
            id: item.id,
            name: item.name,
            widthCM: w,
            depthCM: d,
            heightCM: item.heightCM,
            in: room,
            offsetX: offsetX,
            offsetZ: offsetZ,
            yawDegrees: yawDegrees,
            checkObstacles: checkObstacles
        )
    }

    static func placementPreview(
        id: String,
        name: String,
        widthCM: Int,
        depthCM: Int,
        heightCM: Int? = nil,
        in room: RoomGeometry,
        offsetX: Double = 0,
        offsetZ: Double = 0,
        yawDegrees: Double? = nil,
        checkObstacles: Bool = true
    ) -> PlacementPreviewBox {
        let fitCheck = evaluate(id: id, name: name, widthCM: widthCM, depthCM: depthCM, heightCM: heightCM, in: room)
        let visualHeightM = heightCM.flatMap { $0 > 0 ? Double($0) / 100.0 : nil } ?? defaultPreviewHeightM
        let extents = Size3D(
            width: Double(widthCM) / 100.0,
            height: visualHeightM,
            depth: Double(depthCM) / 100.0
        )

        // Choose 0° vs 90° yaw against the actual world-space X/Z bounds of the room when no manual yaw is given.
        let unrotatedMin = min(room.bounds.size.width - extents.width, room.bounds.size.depth - extents.depth)
        let rotatedMin = min(room.bounds.size.width - extents.depth, room.bounds.size.depth - extents.width)
        let effectiveYaw: Double
        if let yawDegrees {
            effectiveYaw = yawDegrees
        } else {
            effectiveYaw = rotatedMin > unrotatedMin ? 90.0 : 0.0
        }
        let normalizedYaw = ((effectiveYaw.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let rotated90 = abs(normalizedYaw - 90.0) < 45.0 || abs(normalizedYaw - 270.0) < 45.0

        let center = Point3D(
            x: room.bounds.center.x + offsetX,
            y: room.bounds.min.y + extents.height / 2.0,
            z: room.bounds.center.z + offsetZ
        )
        let rotation = Rotation3D(angle: Angle2D(degrees: normalizedYaw), axis: .y)
        let pose = Pose3D(position: center, rotation: rotation)

        // Compute rotated XZ half-extents for the bounds check.
        let rad = normalizedYaw * .pi / 180.0
        let cosA = abs(cos(rad))
        let sinA = abs(sin(rad))
        let halfW = (extents.width * cosA + extents.depth * sinA) / 2.0
        let halfD = (extents.width * sinA + extents.depth * cosA) / 2.0
        let minX = center.x - halfW
        let maxX = center.x + halfW
        let minZ = center.z - halfD
        let maxZ = center.z + halfD

        var status: PlacementPreviewBox.Status = switch fitCheck.verdict {
        case .comfortable: .pass
        case .tight: .tight
        case .doesNotFit: .blocked
        }
        var reason = fitCheck.note

        let margin = 0.01 // 1 cm tolerance
        let outsideBounds = minX < room.bounds.min.x - margin
            || maxX > room.bounds.max.x + margin
            || minZ < room.bounds.min.z - margin
            || maxZ > room.bounds.max.z + margin

        if outsideBounds {
            status = .blocked
            reason = "Extends outside scanned room bounds."
        } else if checkObstacles {
            let box = FloorBox(center: center, extents: extents, yawDegrees: normalizedYaw)
            if room.detectedObjects.values.contains(where: { box.overlaps(FloorBox($0)) }) {
                status = .blocked
                reason = "Overlaps existing scanned furniture at this position."
            } else {
                // Check door swing clearance (door width or 0.9 m swing radius around door center).
                for door in room.doorSegments {
                    let swingRadius = max(door.lengthM, Double(RoomFitCheck.doorClearanceCM) / 100.0)
                    let dist = box.distance(toX: door.centerX, z: door.centerZ)
                    if dist < swingRadius - margin {
                        if status == .pass { status = .tight }
                        reason = "Encroaches on door swing clearance (\(Int((dist * 100).rounded())) cm from door; target ≥ \(Int((swingRadius * 100).rounded())) cm)."
                        break
                    }
                }
            }
        }

        return PlacementPreviewBox(
            label: name,
            center: center,
            extents: extents,
            pose: pose,
            status: status,
            rotated90Degrees: rotated90,
            yawDegrees: normalizedYaw,
            statusReason: reason,
            fitCheck: fitCheck
        )
    }
}
