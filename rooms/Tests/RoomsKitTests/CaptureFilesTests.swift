import Foundation
import Testing
@testable import RoomsKit

struct CaptureFilesTests {
    @Test func manifestsRoundTrip() throws {
        let capture = try RoomCaptureManifest(flat: "Flat", stamp: "2026-01-02_0304", device: "iPhone", frame_count: 3, has_depth: true)
        #expect(try JSONDecoder().decode(RoomCaptureManifest.self, from: JSONEncoder().encode(capture)) == capture)
        let splat = RoomSplatManifest(flat: "Flat", stamp: "2026-01-02_0304", trainer: "t", iterations: 1, splat_count: 2)
        #expect(try JSONDecoder().decode(RoomSplatManifest.self, from: JSONEncoder().encode(splat)) == splat)
        let item = ItemCaptureManifest(item: "Chair", stamp: "2026-01-02_0304", image_count: 4)
        #expect(try JSONDecoder().decode(ItemCaptureManifest.self, from: JSONEncoder().encode(item)) == item)
    }

    @Test func alignmentErrorIsOptionalAndNeverNegative() throws {
        func capture(_ error: Double?) throws -> RoomCaptureManifest {
            try RoomCaptureManifest(flat: "F", stamp: "s", device: "d", frame_count: 1, has_depth: false, alignment_error_m: error)
        }
        for error in [0, 0.12, nil] {
            let data = try JSONEncoder().encode(capture(error))
            #expect(try JSONDecoder().decode(RoomCaptureManifest.self, from: data).alignment_error_m == error)
            #expect(String(decoding: data, as: UTF8.self).contains("alignment_error_m") == (error != nil))
        }
        for error in [-0.01, .nan, .infinity] {
            #expect(throws: ScanFormatError.self) { try capture(error) }
        }
        let valid = String(decoding: try JSONEncoder().encode(capture(0.5)), as: UTF8.self)
        let negative = Data(valid.replacing("0.5", with: "-0.5").utf8)
        #expect(throws: ScanFormatError.self) { try JSONDecoder().decode(RoomCaptureManifest.self, from: negative) }
    }

    @Test func rejectsBadTransformAndUnknownFormat() throws {
        #expect(throws: ScanFormatError.self) {
            try RoomCaptureManifest(flat: "F", stamp: "s", device: "d", frame_count: 1, has_depth: false, room_from_capture: [1])
        }
        let unknown = Data(#"{"format":"sjel-room-splat/9","flat":"F","stamp":"s","trainer":"t","iterations":1,"splat_count":1}"#.utf8)
        #expect(throws: ScanFormatError.self) { try JSONDecoder().decode(RoomSplatManifest.self, from: unknown) }
    }
}
