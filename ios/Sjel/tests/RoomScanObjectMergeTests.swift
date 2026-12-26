import RoomsKit
import XCTest
@testable import Sjel

final class RoomScanObjectMergeTests: XCTestCase {
    func testRoomNamesSurviveSavingAndLoading() throws {
        let kitchen = UUID(), study = UUID()
        let data = try JSONEncoder().encode(RoomLabels([(kitchen, "Kitchen"), (study, "Alex' study")]))
        let loaded = try JSONDecoder().decode(RoomLabels.self, from: data)
        XCTAssertEqual(loaded[kitchen], "Kitchen")
        XCTAssertEqual(loaded[study], "Alex' study")
        XCTAssertNil(loaded[UUID()])
    }

    func testSingleRoomPreservesClassicIDsAndRoundTripsJSON() throws {
        let merged = try RoomScanObjectMerger.merge([
            LabeledRoomObjects(label: "Living Room", objects: [
                RawScanObject(category: "chair", confidence: "high", dimensions_m: [0.5, 0.8, 0.5], source_id: "u1"),
                RawScanObject(category: "chair", confidence: "medium", dimensions_m: [0.5, 0.8, 0.5], source_id: "u2"),
                RawScanObject(category: "table", confidence: "unknown", dimensions_m: [1.4, 0.75, 0.8], source_id: "   "),
            ])
        ])

        XCTAssertEqual(merged.objects.map(\.id), ["Chair0", "Chair1", "Table0"])
        XCTAssertEqual(merged.objects.map(\.category), ["Chair", "Chair", "Table"])
        XCTAssertEqual(merged.objects.map(\.confidence), ["high", "medium", "low"])
        XCTAssertNil(merged.objects[2].source_id)

        let data = try JSONEncoder().encode(merged)
        let decoded = try JSONDecoder().decode(ScanObjects.self, from: data)
        XCTAssertEqual(decoded.objects, merged.objects)
    }

    func testMultiRoomPrefixesRoomSlugsAndDisambiguatesDuplicateLabels() throws {
        let merged = try RoomScanObjectMerger.merge([
            LabeledRoomObjects(label: "Living Room", objects: [
                RawScanObject(category: "sofa", confidence: "high", dimensions_m: [2.2, 0.85, 0.95], source_id: "s1"),
                RawScanObject(category: "table", confidence: "high", dimensions_m: [1.1, 0.45, 0.6], source_id: "s2"),
            ]),
            LabeledRoomObjects(label: "Bedroom", objects: [
                RawScanObject(category: "bed", confidence: "high", dimensions_m: [1.8, 0.55, 2.0], source_id: "s3"),
            ]),
            LabeledRoomObjects(label: "Bedroom", objects: [
                RawScanObject(category: "bed", confidence: "medium", dimensions_m: [1.4, 0.5, 2.0], source_id: "s4"),
            ]),
            LabeledRoomObjects(label: "   ", objects: [
                RawScanObject(category: "washerDryer", confidence: "high", dimensions_m: [0.6, 0.85, 0.6], source_id: "s5"),
            ]),
        ])

        XCTAssertEqual(
            merged.objects.map(\.id),
            ["LivingRoom-Sofa0", "LivingRoom-Table0", "Bedroom-Bed0", "Bedroom2-Bed0", "Room4-WasherDryer0"]
        )
        // Category must stay pure for Mac RoomObjectMatcher hints and fittings.
        XCTAssertEqual(
            merged.objects.map(\.category),
            ["Sofa", "Table", "Bed", "Bed", "WasherDryer"]
        )
    }

    func testMultiRoomDeduplicatesSharedSourceIDKeepingHigherConfidence() throws {
        let merged = try RoomScanObjectMerger.merge([
            LabeledRoomObjects(label: "Hallway", objects: [
                RawScanObject(category: "storage", confidence: "low", dimensions_m: [1.0, 1.8, 0.4], source_id: "shared-uuid"),
                RawScanObject(category: "chair", confidence: "high", dimensions_m: [0.5, 0.8, 0.5], source_id: "hall-chair"),
            ]),
            LabeledRoomObjects(label: "Kitchen", objects: [
                RawScanObject(category: "storage", confidence: "high", dimensions_m: [1.05, 1.82, 0.42], source_id: "shared-uuid"),
                RawScanObject(category: "chair", confidence: "low", dimensions_m: [0.48, 0.79, 0.48], source_id: "hall-chair"),
                RawScanObject(category: "table", confidence: "medium", dimensions_m: [1.6, 0.75, 0.9], source_id: "kitchen-table"),
            ]),
        ])

        XCTAssertEqual(merged.objects.count, 3)
        XCTAssertEqual(merged.objects[0].id, "Hallway-Storage0")
        XCTAssertEqual(merged.objects[0].confidence, "high")
        XCTAssertEqual(merged.objects[0].dimensions_m, [1.05, 1.82, 0.42])

        // Lower-confidence duplicate must not downgrade an existing high-confidence detection.
        XCTAssertEqual(merged.objects[1].id, "Hallway-Chair0")
        XCTAssertEqual(merged.objects[1].confidence, "high")
        XCTAssertEqual(merged.objects[1].dimensions_m, [0.5, 0.8, 0.5])

        XCTAssertEqual(merged.objects[2].id, "Kitchen-Table0")
    }

    func testInvalidDimensionsStillFailScanObjectsContract() {
        XCTAssertThrowsError(try RoomScanObjectMerger.merge([
            LabeledRoomObjects(label: "Kitchen", objects: [
                RawScanObject(category: "table", confidence: "high", dimensions_m: [1.0, -0.5, 0.8], source_id: "bad"),
            ])
        ]))
    }
}
