import Foundation
import RoomsKit
import Testing

@Suite("RoomsKit")
struct RoomsKitTests {
    @Test("ScanObjects validates units, duplicate IDs, and dimensions")
    func scanObjectsValidation() throws {
        let bed = ScanObject(id: "bed-1", category: "bed", confidence: "high", dimensions_m: [1.6, 0.55, 2.0])
        #expect(bed.widthCM == 160)
        #expect(bed.heightCM == 55)
        #expect(bed.depthCM == 200)

        let valid = try ScanObjects(objects: [bed])
        let data = try JSONEncoder().encode(valid)
        let decoded = try JSONDecoder().decode(ScanObjects.self, from: data)
        #expect(decoded.objects == [bed])

        #expect(throws: ScanFormatError.self) {
            _ = try ScanObjects(objects: [bed, bed])
        }
        #expect(throws: ScanFormatError.self) {
            _ = try ScanObjects(objects: [ScanObject(id: "bad", category: "chair", confidence: "low", dimensions_m: [-0.5, 1.0, 1.0])])
        }
        let badUnits = Data(#"{"units":"feet","objects":[]}"#.utf8)
        #expect(throws: ScanFormatError.self) {
            _ = try JSONDecoder().decode(ScanObjects.self, from: badUnits)
        }
    }

    @Test("SjelHandoff round-trips destination and soundscape mode")
    func handoffRoundTrip() {
        let info = SjelHandoff.makeUserInfo(destination: .rooms, soundscapeMode: "focus")
        #expect(SjelHandoff.destination(from: info) == .rooms)
        #expect(SjelHandoff.soundscapeMode(from: info) == "focus")
    }
}
