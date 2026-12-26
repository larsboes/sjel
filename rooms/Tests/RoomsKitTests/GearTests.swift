import Foundation
@testable import RoomsKit
import SjelKit
import Testing

struct GearTests {
    private static func outline(_ items: [GearItem], all: [GearItem]? = nil, by grouping: GearGrouping = .room) -> [String] {
        GearSection.sections(of: items, by: grouping, places: GearPlaces(all ?? items)).flatMap { section in
            section.groups.map { "\(section.title) / \($0.title): \($0.items.map(\.name).joined(separator: ", "))" }
        }
    }

    @Test func groupsByRoomThenShelf() throws {
        let items = sampleGear([
            "Shelf": ["location": "Hallway", "scan_object": "Flat/2026-01-01/Storage0"],
            "Bag": ["container": "[[Shelf]]"],
            "Box": ["container": "[[Atlas/Items/shelf|Shelf]]"],
            "Cable": ["container": "[[Box]]"],
            "Bed": ["location": "[[Areas/Housing/Flat/Flat|Flat]]", "scan_object": "Flat/2026-01-01/Bed0"],
            "Lamp": ["location": "Hallway"],
            "Mug": ["location": ""],
        ])
        let places = GearPlaces(items)
        #expect(Self.outline(items) == [
            "Flat / Furniture: Bed",
            "Hallway / Box: Cable",
            "Hallway / Shelf: Shelf, Bag, Box",
            "Hallway / Not in a shelf: Lamp",
            "No room / : Mug",
        ])
        #expect(Self.outline(items.filter { $0.name == "Cable" }, all: items) == ["Hallway / Box: Cable"], "A hidden shelf still gives the room")
        #expect(Self.outline(items, by: .none).count == 1)
        #expect(places.rooms == ["Flat", "Hallway"])
        #expect(places.shelves == ["Box", "Shelf"])
    }

    /// The web app tests the same cases.
    @Test func findsTheSameItemsAsTheWeb() throws {
        struct Cases: Decodable {
            struct Item: Decodable { let name: String, fields: [String: RecordValue] }
            struct Search: Decodable { let why, text: String, found: [String] }
            let items: [Item], searches: [Search]
        }
        let file = URL(filePath: #filePath).appending(path: "../../../../web/test/phone/gear-cases.json").standardizedFileURL
        let cases = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: file))
        let items = cases.items.map { sampleItem($0.name, $0.fields) }, places = GearPlaces(items)
        for search in cases.searches {
            var filter = GearFilter()
            filter.search = search.text
            #expect(filter.apply(to: items, places: places).map(\.name) == search.found, "\(search.why)")
        }
    }

    @Test func survivesShelvesInsideEachOtherAndMissingShelves() throws {
        let items = sampleGear(["A": ["container": "[[B]]"], "B": ["container": "[[A]]"], "C": ["container": "Attic box"]])
        #expect(Self.outline(items) == ["No room / A: B", "No room / Attic box: C", "No room / B: A"])
    }

    @Test func chipsCountWhatTheSearchFinds() throws {
        let items = sampleGear([
            "Jacket": ["category": "Clothing", "location": "Hallway"], "Shirt": ["category": "clothing", "status": "wishlist"], "Lamp": ["category": "tech"],
        ])
        let places = GearPlaces(items)
        var filter = GearFilter()
        #expect(filter.choices(for: items, places: places).map { "\($0.title) \($0.count)" } == ["All 3", "No Room 2", "Clothing 2", "Tech 1"])
        filter.kind = .noRoom
        #expect(filter.apply(to: items, places: places).map(\.name) == ["Lamp", "Shirt"])
        filter.kind = .category("tech")
        filter.status = "wishlist"
        #expect(filter.choices(for: items, places: places).last == .init(kind: .category("tech"), count: 0), "The chosen chip stays")
        filter = GearFilter()
        filter.search = "hallway"
        #expect(filter.apply(to: items, places: places).map(\.name) == ["Jacket"])
    }

    @Test func aPlaceNamesOnlyWhatChanges() throws {
        let bed = sampleItem("Bed", ["location": "[[Areas/Housing/Flat/Flat|Flat]]", "container": "[[Box]]"])
        #expect(try bed.placing(room: "Flat", shelf: "Box").isEmpty, "An unchanged link stays")
        #expect(try bed.placing(room: nil, shelf: nil).isEmpty)
        #expect(try bed.placing(room: " Hall ", shelf: "[[Hall Shelf]]") == ["location": "Hall", "container": "Hall Shelf"])
        #expect(try bed.placing(room: "", shelf: "") == ["location": "", "container": ""])
        #expect(throws: GearPlaceError.insideItself("Bed")) { try bed.placing(room: nil, shelf: "bed") }
    }

    @Test func aNewItemLeavesBlankValuesOutAndListsItsFiles() {
        let item = NewItem(name: "Desk Lamp", status: "owned", category: "household", brand: " ", barcode: "42", location: "Hall", container: "Hall Shelf")
        #expect(item.values(day: "2026-01-02") == [
            "status": "owned", "category": "household", "barcode": "42", "location": "Hall", "container": "Hall Shelf", "added": "2026-01-02",
        ])
        #expect(NewItem.text(photos: ["![[p.jpg]]", "![[q.jpg]]"], documents: ["![[d.pdf]]"])
            == "## Photos\n\n![[p.jpg]]\n\n![[q.jpg]]\n\n## Documents\n\n![[d.pdf]]\n")
        #expect(NewItem.text().isEmpty)
    }
}
