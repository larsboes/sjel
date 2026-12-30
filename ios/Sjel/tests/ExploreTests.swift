import SjelKit
import XCTest
@testable import Sjel

/// `ExploreSnapshotTests` in SjelKit covers the snapshot, the pins and the layers.
@MainActor final class ExploreTests: XCTestCase {
    func testWriteUsesRevisionFromServerRejectingStaleUndo() async throws {
        let server = ExploreExample(), base = SampleHomelabServer.address
        let remove = ExploreEdit(from: "film:tide", to: "trip:coast", relation: "film", revision: 4, active: false)
        let undo = try await remove.send(server: base, transport: server.send)
        XCTAssertTrue(undo.active)
        XCTAssertEqual(undo.revision, 5)
        let redo = try await undo.send(server: base, transport: server.send)
        XCTAssertEqual(redo.revision, 6)
        do {
            _ = try await undo.send(server: base, transport: server.send)
            XCTFail("Undo must use the exact revision")
        } catch ExploreEdit.Failure.changed {}
    }
}
