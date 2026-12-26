import Foundation
@testable import SjelKit
import SwiftUI
import Testing

@Suite struct TripPackingTests {
    /// The answer that the web app tests too: the same item ID and count on both sides.
    @Test func readsTheSharedContract() throws {
        let file = URL(filePath: #filePath).appending(path: "../../../../web/test/offline-trip-v1.json").standardizedFileURL
        let packing = try #require(try TripCopy.read(Data(contentsOf: file)).trip?.packing)
        #expect(packing.lines == [.init(id: "l1", itemID: "00000000-0000-4000-8000-000000000001", name: "Prüflampe", count: 2, isPacked: false, bag: "")])
        #expect(packing.bags.map(\.title) == ["No bag yet"])
    }

    @Test func groupsByBagInTheOrderOfTheWebApp() throws {
        let packing = try #require(try TripCopy.read(SampleTripServer.trip()).trip?.packing)
        #expect(packing.bags.map(\.title) == ["Wearing", "Carry-on", "Main bag", "No bag yet"])
        #expect(packing.bags.map(\.packed) == [1, 1, 1, 0])
        #expect((packing.packed, packing.lines.count, packing.isDone) == (3, 6, false))
        #expect(packing.lines.last?.itemID == nil)
    }

    /// `change` edits the trip of the sample answer.
    private func packing(_ change: (inout [String: Any]) -> Void) throws -> TripPacking? {
        var answer = try #require(JSONSerialization.jsonObject(with: SampleTripServer.trip()) as? [String: Any])
        var trip = try #require(answer["trip"] as? [String: Any])
        change(&trip)
        answer["trip"] = trip
        return try #require(try TripCopy.read(JSONSerialization.data(withJSONObject: answer)).trip).packing
    }

    @Test func showsNothingForAHiddenOrEmptyList() throws {
        #expect(try packing { $0["packing"] = [Any]() } == nil)
        #expect(try packing { $0["packing"] = nil } == nil)
        #expect(try packing { trip in
            var plan = trip["plan"] as! [String: Any]
            plan["custom"] = ["hidden": ["packing"]]
            trip["plan"] = plan
        } == nil)
    }

    @Test func aLineWithoutItsItemStays() throws {
        let packing = try #require(try packing { $0["gear"] = [String: Any]() })
        #expect(packing.lines.count == 6)
        #expect(packing.lines.first?.name == "Walking Shoes")
        #expect(packing.bags.map(\.title) == ["No bag yet"])
    }

    /// Set `SJEL_SNAPSHOT_DIR` to keep the images.
    @Test @MainActor func draws() throws {
        let packing = try #require(try TripCopy.read(SampleTripServer.trip()).trip?.packing)
        for scheme in [ColorScheme.light, .dark] {
            for isOpen in [false, true] {
                let view = TripPackingGroup(packing, isOpen: isOpen).padding().frame(width: 390).background(SjelSurface.canvas).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.cgImage)
                if let folder = ProcessInfo.processInfo.environment["SJEL_SNAPSHOT_DIR"] {
                    let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                    try data?.write(to: URL(filePath: folder).appending(path: "packing-\(isOpen ? "open" : "closed")-\(scheme == .dark ? "dark" : "light").png"))
                }
            }
        }
    }
}
