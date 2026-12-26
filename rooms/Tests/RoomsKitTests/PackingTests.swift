import Foundation
@testable import RoomsKit
import Testing

struct PackingTests {
    @Test func packsForTheKindOfTrip() throws {
        let items = sampleGear([
            "Shirt": ["status": "owned", "packable": "compact", "trip_types": ["all"], "pack_location": "wearing", "weight_g": 200],
            "Gloves": ["status": "owned", "packable": "yes", "trip_types": ["winter", "hiking"], "pack_location": "carry-on", "weight_g": 80],
            "Suit": ["status": "owned", "packable": "bulky", "trip_types": ["business"], "pack_location": "checked"],
            "Mat": ["status": "owned", "packable": "yes"],
            "Sofa": ["status": "owned", "packable": "no", "trip_types": ["all"]],
            "Wish": ["status": "wishlist", "packable": "yes", "trip_types": ["all"]],
        ])
        var list = PackingList()
        #expect(PackingList.types(in: items) == ["business", "hiking", "winter"])
        #expect(list.items(from: items).map(\.name) == ["Gloves", "Mat", "Shirt", "Suit"])
        list.types = ["winter", "city"]
        #expect(list.sections(from: items).map { "\($0.title): \($0.groups[0].items.map(\.name).joined())" } == ["Wearing: Shirt", "Carry-On: Gloves"])
        list.types = []
        #expect(list.sections(from: items).map(\.title) == ["Wearing", "Carry-On", "Checked Bag", "No Bag Yet"])
        #expect(list.weight(of: list.items(from: items)) == .init(bagG: 80, wornG: 200, unknown: 2))
        var filter = GearFilter()
        filter.status = "packing"
        #expect(filter.apply(to: items, places: GearPlaces(items)).count == 4)
    }

    @Test func theListSurvivesAndRefusesANewerFormat() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "PackingTests-\(UUID())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = PackingList.url(folder: folder)
        #expect(url.path == folder.appending(path: "Packing.json").path)
        let store = PackingStore(url)
        #expect(try await store.read() == PackingList())
        try await store.update { $0.packed.append("Shirt") }
        try await store.update { $0.types = ["city"] }
        let saved = try await PackingStore(url).read()
        #expect(saved.packed == ["Shirt"] && saved.types == ["city"])
        let newer = #"{"schema":2,"types":[],"packed":[]}"#
        try newer.write(to: url, atomically: true, encoding: .utf8)
        await #expect(throws: PackingList.Failure.self) { try await store.update { $0.packed = [] } }
        #expect(try String(contentsOf: url, encoding: .utf8) == newer)
    }

    @Test func ordersTheWishlist() throws {
        let items = sampleGear([
            "Second": ["status": "wishlist", "priority": 2], "First": ["status": "wishlist", "priority": 1, "purchase_decision": "Buy in black"],
            "Shop": ["status": "wishlist", "shop_url": "https://example.com/a"], "Later": ["status": "wishlist", "category": "tech", "shop_url": "https://example.com/b", "purchase_decision": "Deferred"],
            "Odd": ["status": "wishlist", "category": "tech", "shop_url": "file:///etc/hosts", "black_friday_review": true, "wish_groups": ["[[Atlas/Items/Phone, Watch and more|Phone]]", "[[Bath]]"]],
            "Old": ["status": "retired"],
        ])
        let odd = try #require(items.first { $0.name == "Odd" })
        #expect(GearSection.wishes(items.filter { $0.status == "wishlist" }).map { "\($0.title): \($0.groups[0].items.map(\.name).joined(separator: ","))" }
            == ["Buy Next: First,Second", "Watching: Shop", "Tech: Later,Odd"])
        #expect(items.first { $0.name == "First" }?.detail == "Buy in black")
        #expect(odd.details.shopURL == nil, "Only a web address opens")
        #expect(odd.details.wishGroups == ["Phone, Watch and more", "Bath"])
        let places = GearPlaces(items)
        var filter = GearFilter()
        #expect(filter.choices(for: items, places: places).last == .init(kind: .retired, count: 1))
        filter.status = "wishlist"
        filter.kind = .wishes("Bath")
        #expect(filter.apply(to: items, places: places).map(\.name) == ["Odd"])
        #expect(filter.choices(for: items, places: places).contains(.init(kind: .blackFriday, count: 1)))
    }

    @Test func aDraftNamesOnlyWhatChanged() throws {
        let item = sampleItem("Lamp", ["brand": "Acme", "trip_types": ["city", "all"], "weight_g": 200])
        var draft = GearDraft(item)
        #expect(try draft.changes(to: item).isEmpty)
        draft.weight = "1.5"
        #expect(throws: GearDraft.Failure.notANumber("Weight")) { try draft.changes(to: item) }
        draft.weight = " "
        draft.shop = "javascript:alert(1)"
        #expect(throws: GearDraft.Failure.notALink("Shop")) { try draft.changes(to: item) }
        draft.shop = "https://example.com/lamp"
        draft.status = "wishlist"
        draft.tripTypes = ["winter", "all"]
        draft.decision = "Wait: \"sale\""
        #expect(try draft.changes(to: item) == [
            "weight_g": "", "shop_url": "https://example.com/lamp", "status": "wishlist", "trip_types": ["all", "winter"],
            "purchase_decision": "Wait: \"sale\"",
        ])
    }
}
