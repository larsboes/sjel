import CoreGraphics
import Foundation
import RoomsKit
import RoomsUI
import SjelKit
import Testing
@testable import Sjel

@MainActor @Suite struct ItemPhotoTests {
    @Test func aPhotoAddsAnItemOrGoesToTheOneWithItsName() async throws {
        let vault = FileManager.default.temporaryDirectory.appending(path: "ItemPhotoTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: vault) }
        let server = SampleRecordServer(SharedRecord(id: "a", name: "Lamp", revision: "1", fields: ["status": "owned"], text: "Mine\n"))
        let gear = GearModel(server.store()) { GearItem.all($0, vault: vault) }
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage()), date = Date(timeIntervalSince1970: 1_767_355_200)
        func save(_ name: String) async throws {
            _ = try await VaultPhotoExporter.saveToItem(image: image, rawName: name, status: "wishlist", category: "tech", gear: gear, vaultRoot: vault, date: date)
        }
        func photos(_ name: String) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: vault.appending(path: "Atlas/Items/Assets/\(name)").path).sorted()
        }

        try await save("lamp")
        try await save("Lamp")
        #expect(try photos("Lamp") == ["Lamp 2026-01-02 2.jpg", "Lamp 2026-01-02.jpg"])
        let lamp = try #require(server.record("a"))
        #expect(lamp.fields == ["status": "owned"])
        #expect(lamp.text == "Mine\n\n## Photos\n\n![[Atlas/Items/Assets/Lamp/Lamp 2026-01-02.jpg]]\n![[Atlas/Items/Assets/Lamp/Lamp 2026-01-02 2.jpg]]\n")

        try await save("Desk: Oak")
        #expect(gear.item(named: "Desk Oak")?.status == "wishlist")
        #expect(gear.item(named: "Desk Oak")?.photoURL != nil)

        // An item that cannot be saved leaves no photo behind.
        server.set { $0.editable = false }
        await #expect(throws: RecordStore.Failure.readOnly) { try await save("Lamp") }
        #expect(try photos("Lamp").count == 2)
    }
}
