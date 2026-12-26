import Foundation
import RoomsKit
import SjelKit
import Testing
@testable import Sjel

enum RoomObjectsTests {
    @Test static func main() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "RoomObjectsTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let scan = root.appending(path: "Vault/Areas/Housing/Flat/Scans/2026-09-23")
        try FileManager.default.createDirectory(at: scan, withIntermediateDirectories: true)

        // Sjel draft.json shape, as in Flat/Scans/2026-09-23.
        try Data(#"{"room":{"objects":[{"id":"Bed0","category":"Bed","confidence":"low","dimensions_m":[1.55,0.58,2.04],"source_id":"x","transform":[]}]}}"#.utf8)
            .write(to: scan.appending(path: "draft.json"))
        let objects = try RoomCatalog.readObjects(in: scan)
        #expect(objects.count == 1 && objects[0].widthCM == 155 && objects[0].depthCM == 204 && objects[0].heightCM == 58)
        // objects.json wins over draft.json.
        let sofa = ScanObject(id: "Sofa0", category: "Sofa", confidence: "high",
                              dimensions_m: [1.9, 0.7, 0.7], source_id: "y")
        let sidecar = scan.appending(path: "objects.json")
        // Independent wire fixture: capture must emit these keys and the Mac must read them.
        let fixture = Data(#"{"units":"meters","objects":[{"id":"Sofa0","category":"Sofa","confidence":"high","dimensions_m":[1.9,0.7,0.7],"source_id":"y"}]}"#.utf8)
        let encoded = try JSONEncoder().encode(ScanObjects(objects: [sofa]))
        let expected = try JSONSerialization.jsonObject(with: fixture) as? NSDictionary
        let actual = try JSONSerialization.jsonObject(with: encoded) as? NSDictionary
        #expect(expected != nil && expected == actual)
        try fixture.write(to: sidecar)
        let decoded = try RoomCatalog.readObjects(in: scan)
        #expect(decoded == [sofa])
        for bad in [#"{"objects":[{"id":"x","category":"Bed","confidence":"low","dimensions_m":[1,2]}]}"#,
                    #"{"units":"cm","objects":[]}"#, "broken"] {
            try Data(bad.utf8).write(to: sidecar)
            do {
                _ = try RoomCatalog.readObjects(in: scan)
                preconditionFailure("Malformed sidecar fell back to historical data")
            } catch is ScanFormatError {}
        }
        do {
            _ = try ScanObjects(objects: [sofa, sofa])
            preconditionFailure("Duplicate ID accepted")
        } catch is ScanFormatError {}
        try JSONEncoder().encode(ScanObjects(objects: [])).write(to: sidecar)
        let empty = try RoomCatalog.readObjects(in: scan)
        #expect(empty.isEmpty)

        let item = GearDetailsTests.item
        let bed = objects[0], link = ItemLink.values(flat: "Flat", stamp: "2026-09-23", object: bed)
        #expect(link == ["location": "[[Areas/Housing/Flat/Flat|Flat]]", "scan_object": "Flat/2026-09-23/Bed0"])
        #expect(ItemLink.values(flat: "Flat", stamp: "2026-09-23", object: nil) == ["scan_object": ""], "unlink keeps the location")
        let size: [String: RecordValue] = ["width_cm": 140, "depth_cm": 210, "height_cm": 40]
        #expect(RoomObjectMatcher.suggestions(for: bed, items: [item("Bed white", size)]).count == 1)
        let linked = item("Bed white", size.merging(link) { $1 })
        #expect(linked.location == "Flat" && linked.scanObject == "Flat/2026-09-23/Bed0")
        #expect(RoomObjectMatcher.suggestions(for: bed, items: [linked]).isEmpty, "a linked item is not proposed again")

        // Carry-over proposals match items linked to an older scan of the same flat 1-to-1.
        let oldLinkedBed = item("Bett", ["width_cm": 200, "depth_cm": 160, "height_cm": 50, "scan_object": "Flat/2026-10-01/Bed0"])
        let newScanObjects = [
            ScanObject(id: "Bed0", category: "Bed", confidence: "high", dimensions_m: [2.02, 0.52, 1.58]),
            ScanObject(id: "Table0", category: "Table", confidence: "high", dimensions_m: [1.4, 0.75, 0.7]),
        ]
        let carryOver = RoomLinkMigrator.proposals(
            flat: "Flat",
            newStamp: "2026-12-11_2200",
            newObjects: newScanObjects,
            items: [oldLinkedBed]
        )
        #expect(carryOver.count == 1 && carryOver[0].targetObject.id == "Bed0", "Expected Bed0 carry-over")
        let alreadyCurrent = item("Bett", ["width_cm": 200, "depth_cm": 160, "height_cm": 50, "scan_object": "Flat/2026-12-11_2200/Bed0"])
        #expect(RoomLinkMigrator.proposals(flat: "Flat", newStamp: "2026-12-11_2200", newObjects: newScanObjects, items: [alreadyCurrent]).isEmpty)

        // Scan diff detects added/removed/matched furniture and area delta.
        let diff = RoomScanDiff.compare(
            olderTitle: "2026-10-01",
            olderSummary: (walls: 4, doors: 1, windows: 1, areaSqM: 18.0),
            olderObjects: [
                ScanObject(id: "Bed0", category: "Bed", confidence: "high", dimensions_m: [2.0, 0.5, 1.6]),
                ScanObject(id: "Chair0", category: "Chair", confidence: "high", dimensions_m: [0.5, 0.8, 0.5]),
            ],
            newerTitle: "2026-12-11",
            newerSummary: (walls: 4, doors: 1, windows: 1, areaSqM: 18.5),
            newerObjects: [
                ScanObject(id: "Bed0", category: "Bed", confidence: "high", dimensions_m: [2.02, 0.5, 1.58]),
                ScanObject(id: "Table0", category: "Table", confidence: "high", dimensions_m: [1.4, 0.75, 0.7]),
            ]
        )
        #expect(diff.matchedCount == 1)
        #expect(diff.addedObjects.map(\.category) == ["Table"])
        #expect(diff.removedObjects.map(\.category) == ["Chair"])
        #expect(abs((diff.areaDeltaSqM ?? 0) - 0.5) < 0.01)

        // Multi-room prefix extraction groups furniture by room name cleanly.
        let multiObj = ScanObject(id: "living-room-Sofa0", category: "Sofa", confidence: "high", dimensions_m: [2.2, 0.85, 0.95])
        let singleObj = ScanObject(id: "Sofa0", category: "Sofa", confidence: "high", dimensions_m: [2.2, 0.85, 0.95])
        #expect(multiObj.roomGroupLabel == "Living Room", "Got \(String(describing: multiObj.roomGroupLabel))")
        #expect(singleObj.roomGroupLabel == nil)

        print("Passed RoomObjectsTests: Sjel and iPhone object files, link, unlink, carry-over, diff, and room grouping.")
    }
}
