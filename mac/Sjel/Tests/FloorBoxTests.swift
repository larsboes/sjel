import Foundation
import Spatial
import Testing
@testable import Sjel

struct FloorBoxTests {
    /// The planner of the web app tests the same cases.
    @Test func overlapsInTheSameCasesAsTheWeb() throws {
        struct Cases: Decodable {
            struct Pair: Decodable { let why: String, a, b: [Double], overlaps: Bool }
            let overlaps: [Pair]
        }
        let file = URL(filePath: #filePath).appending(path: "../../../../web/test/phone/plan-cases.json").standardizedFileURL
        func box(_ v: [Double]) -> FloorBox { FloorBox(x: v[0], z: v[1], width: v[2], depth: v[3], turn: v[4]) }
        for pair in try JSONDecoder().decode(Cases.self, from: Data(contentsOf: file)).overlaps {
            #expect(box(pair.a).overlaps(box(pair.b)) == pair.overlaps, "\(pair.why)")
            #expect(box(pair.b).overlaps(box(pair.a)) == pair.overlaps, "\(pair.why)")
        }
    }

    /// The corners must be where the 3D view and the floor plan draw them.
    @Test func turnsLikeTheDrawnPiece() {
        let turned = Rotation3D(angle: Angle2D(degrees: 30), axis: .y).quaternion.act(SIMD3<Double>(1, 0, 0.5))
        let corner = FloorBox(center: .init(x: 0, y: 0, z: 0), extents: .init(width: 2, height: 1, depth: 1), yawDegrees: 30).corners()[2]
        #expect(abs(corner.x - turned.x) < 1e-9 && abs(corner.y - turned.z) < 1e-9)
    }

    /// A turned sofa of the scan leaves its outer corners free.
    @Test func aPieceFitsBesideTurnedFurnitureOfTheScan() {
        let center = Point3D(x: 0, y: 0.4, z: 0), rotation = Rotation3D(angle: Angle2D(degrees: 45), axis: .y)
        let sofa = DetectedObjectVolume(sourceID: "sofa", center: center, extents: .init(width: 2, height: 0.8, depth: 0.4),
                                        pose: .init(position: center, rotation: rotation))
        let room = RoomGeometry(widthCM: 440, depthCM: 340, doorCount: 0, wallCount: 4, detectedObjects: ["sofa": sofa])
        func status(_ x: Double, _ z: Double) -> PlacementPreviewBox.Status {
            RoomClearanceEvaluator.placementPreview(id: "stool", name: "Stool", widthCM: 40, depthCM: 40, in: room, offsetX: x, offsetZ: z, yawDegrees: 0).status
        }
        #expect(status(0.6, 0.6) != .blocked)
        #expect(status(0.5, -0.5) == .blocked)
    }

    @Test func measuresTheDistanceToATurnedPiece() {
        #expect(abs(FloorBox(x: 0, z: 0, width: 2, depth: 1, turn: 90).distance(toX: 1.5, z: 0) - 1) < 1e-9)
        #expect(FloorBox(x: 0, z: 0, width: 2, depth: 1, turn: 0).distance(toX: 0.5, z: 0.2) == 0)
    }
}
