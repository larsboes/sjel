import Foundation
import Testing
@testable import Sjel

enum RoomClearanceTests {
    @Test static func main() {
        testComfortableFitWithDoorClearance()
        testTightClearanceNearDoor()
        testDoesNotFitWhenExceedingSpan()
        testExtractsRoomBoundsFromWallTransforms()
        testExtractsFloorPlanSegments()
        testInteractivePlacementDetectsBoundsObstaclesAndDoorSwing()
        testMultiPieceLayoutCollisionAndPersistence()
        print("Passed room fit, clearance, and multi-piece layout tests.")
    }

    private static func check(_ condition: Bool, _ message: String) {
        if !condition {
            fputs("FAILED: \(message)\n", stderr)
            exit(1)
        }
    }

    private static func testComfortableFitWithDoorClearance() {
        let room = RoomGeometry(widthCM: 420, depthCM: 320, doorCount: 1, wallCount: 4)
        let result = RoomClearanceEvaluator.evaluate(id: "desk", name: "Standing Desk", widthCM: 160, depthCM: 80, in: room)
        check(result.verdict == .comfortable, "Expected comfortable fit, got \(result.verdict)")
        check(result.remainingAlongLongCM == 260, "Expected 260 cm long clearance")
        check(result.remainingAlongShortCM == 240, "Expected 240 cm short clearance")
    }

    private static func testTightClearanceNearDoor() {
        let room = RoomGeometry(widthCM: 300, depthCM: 240, doorCount: 1, wallCount: 4)
        let result = RoomClearanceEvaluator.evaluate(id: "bed", name: "Bed 200x180", widthCM: 200, depthCM: 180, in: room)
        check(result.verdict == .tight, "Expected tight clearance, got \(result.verdict)")
        check(result.remainingAlongShortCM == 60, "Expected 60 cm short clearance")
    }

    private static func testDoesNotFitWhenExceedingSpan() {
        let room = RoomGeometry(widthCM: 250, depthCM: 200, doorCount: 0, wallCount: 4)
        let result = RoomClearanceEvaluator.evaluate(id: "sofa", name: "Large Sectional", widthCM: 280, depthCM: 110, in: room)
        check(result.verdict == .doesNotFit, "Expected doesNotFit, got \(result.verdict)")
    }

    private static func testExtractsRoomBoundsFromWallTransforms() {
        let walls = [
            RoomGeometry.CapturedRoomRaw.Surface(
                dimensions: [4.0, 2.5, 0.1],
                transform: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, -1.5, 1]
            ),
            RoomGeometry.CapturedRoomRaw.Surface(
                dimensions: [4.0, 2.5, 0.1],
                transform: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 1.5, 1]
            ),
        ]
        let raw = RoomGeometry.CapturedRoomRaw(walls: walls, doors: [])
        let geometry = RoomGeometry.from(raw: raw)
        check(geometry?.widthCM == 400, "Expected 400 cm room width")
        check(geometry?.depthCM == 300, "Expected 300 cm room depth")
    }

    private static func testExtractsFloorPlanSegments() {
        let walls = [
            RoomGeometry.CapturedRoomRaw.Surface(
                dimensions: [4.0, 2.5, 0.1],
                transform: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, -1.5, 1]
            ),
            RoomGeometry.CapturedRoomRaw.Surface(
                dimensions: [4.0, 2.5, 0.1],
                transform: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 1.5, 1]
            ),
        ]
        let doors = [
            RoomGeometry.CapturedRoomRaw.Surface(
                dimensions: [0.9, 2.1, 0.1],
                transform: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, -1.0, 0, 1.5, 1]
            ),
        ]
        let windows = [
            RoomGeometry.CapturedRoomRaw.Surface(
                dimensions: [1.4, 1.2, 0.1],
                transform: [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0.5, 1.2, -1.5, 1]
            ),
        ]
        let raw = RoomGeometry.CapturedRoomRaw(walls: walls, doors: doors, windows: windows)
        guard let geometry = RoomGeometry.from(raw: raw) else {
            check(false, "Expected valid geometry")
            return
        }
        check(geometry.wallSegments.count == 2, "Expected 2 wall segments")
        check(geometry.doorSegments.count == 1 && geometry.doorSegments[0].lengthCM == 90, "Expected 90 cm door segment")
        check(geometry.windowSegments.count == 1 && geometry.windowSegments[0].lengthCM == 140, "Expected 140 cm window segment")
    }

    private static func testInteractivePlacementDetectsBoundsObstaclesAndDoorSwing() {
        let obstacle = DetectedObjectVolume(
            sourceID: "existing-sofa",
            center: .init(x: 1.0, y: 0.4, z: 0.0),
            extents: .init(width: 1.0, height: 0.8, depth: 0.8),
            pose: .init(position: .init(x: 1.0, y: 0.4, z: 0.0), rotation: .identity)
        )
        let door = FloorPlanSegment(id: "door-0", kind: .door, x1: -0.45, z1: 1.6, x2: 0.45, z2: 1.6)
        let room = RoomGeometry(
            widthCM: 440,
            depthCM: 320,
            doorCount: 1,
            wallCount: 4,
            detectedObjects: ["existing-sofa": obstacle],
            doorSegments: [door]
        )

        // Clean spot on the left side of the room.
        let clear = RoomClearanceEvaluator.placementPreview(
            id: "desk", name: "Desk", widthCM: 120, depthCM: 70, in: room,
            offsetX: -1.0, offsetZ: -0.6, yawDegrees: 0
        )
        check(clear.status == .pass, "Expected pass in clear area, got \(clear.status): \(clear.statusReason)")

        // Overlapping existing sofa at x=1.0, z=0.0.
        let colliding = RoomClearanceEvaluator.placementPreview(
            id: "desk", name: "Desk", widthCM: 120, depthCM: 70, in: room,
            offsetX: 0.9, offsetZ: 0.0, yawDegrees: 0
        )
        check(colliding.status == .blocked, "Expected blocked when overlapping furniture")
        check(colliding.statusReason.contains("Overlaps"), "Expected overlap reason, got \(colliding.statusReason)")

        // Pushed outside room boundary.
        let outside = RoomClearanceEvaluator.placementPreview(
            id: "desk", name: "Desk", widthCM: 120, depthCM: 70, in: room,
            offsetX: 2.0, offsetZ: 0.0, yawDegrees: 0
        )
        check(outside.status == .blocked, "Expected blocked outside bounds")
        check(outside.statusReason.contains("outside"), "Expected bounds reason, got \(outside.statusReason)")

        // Inside door swing clearance near z=1.6.
        let nearDoor = RoomClearanceEvaluator.placementPreview(
            id: "desk", name: "Desk", widthCM: 100, depthCM: 60, in: room,
            offsetX: 0.0, offsetZ: 1.0, yawDegrees: 0
        )
        check(nearDoor.status == .tight, "Expected tight near door swing, got \(nearDoor.status): \(nearDoor.statusReason)")
        check(nearDoor.statusReason.contains("door"), "Expected door reason, got \(nearDoor.statusReason)")
    }

    private static func testMultiPieceLayoutCollisionAndPersistence() {
        let room = RoomGeometry(widthCM: 440, depthCM: 340, doorCount: 0, wallCount: 4)
        let desk = PlacedFurniturePiece(label: "Desk", vaultItemName: "Desk", widthCM: 140, depthCM: 70, heightCM: 75, offsetX: -0.8, offsetZ: 0.0, yawDegrees: 0)
        let sofaSeparate = PlacedFurniturePiece(label: "Sofa", vaultItemName: nil, widthCM: 180, depthCM: 90, heightCM: 85, offsetX: 0.9, offsetZ: 0.0, yawDegrees: 0)
        let separated = RoomLayoutEvaluator.evaluate([desk, sofaSeparate], in: room)
        check(separated.allSatisfy { $0.preview.status == .pass }, "Expected separated pieces to pass")

        let sofaOverlapping = PlacedFurniturePiece(label: "Sofa", vaultItemName: nil, widthCM: 180, depthCM: 90, heightCM: 85, offsetX: -0.5, offsetZ: 0.0, yawDegrees: 0)
        let collided = RoomLayoutEvaluator.evaluate([desk, sofaOverlapping], in: room)
        check(collided.allSatisfy { $0.preview.status == .blocked }, "Expected overlapping pieces to be blocked")
        check(collided[0].preview.statusReason.contains("Sofa"), "Expected pairwise overlap message")

        let dir = FileManager.default.temporaryDirectory.appending(path: "sjel-layout-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let saved = [SavedRoomLayout(name: "Window Desk", pieces: [desk, sofaSeparate])]
        do {
            try RoomLayoutStore.save(saved, in: dir)
            let loaded = try RoomLayoutStore.load(in: dir)
            check(loaded.count == 1 && loaded[0].name == "Window Desk" && loaded[0].pieces.count == 2, "Expected round-trip layout")
        } catch {
            check(false, "Layout save failed: \(error)")
        }
    }
}
