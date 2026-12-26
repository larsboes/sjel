import Foundation
import RoomsKit
import SjelKit
import Testing
@testable import Sjel

struct GearDetailsTests {
    static func item(_ name: String, _ fields: [String: RecordValue] = [:]) -> GearItem {
        GearItem(SharedRecord(id: name, name: name, revision: "1", fields: fields))
    }

    @Test func theFormOffersEveryCategoryInUse() {
        let categories = MacGearCatalog.categories(in: [Self.item("Soap", ["category": "Toiletries"])])
        #expect(categories.contains("toiletries") && categories.count == Set(categories).count)
    }

    @Test func theFormSendsOnlyWhatChanged() throws {
        func values(_ item: GearItem, size: String? = nil, width: String = "", room: String, shelf: String) throws -> [String: RecordValue] {
            try MacGearCatalog.values(for: item, status: item.status, category: item.category, brand: item.brand, size: size ?? item.size,
                                      color: item.color, widthCM: width, depthCM: "", heightCM: "", room: room, shelf: shelf)
        }
        let mug = Self.item("Mug", ["location": "", "size": #"15" \ L"#])
        #expect(try values(mug, room: "", shelf: "").isEmpty, "An item without a state and category gets none")
        #expect(try values(mug, size: " M ", width: "24", room: " Kitchen ", shelf: "Hall Shelf")
            == ["size": "M", "width_cm": "24", "location": "Kitchen", "container": "Hall Shelf"])
        #expect(throws: GearPlaceError.insideItself("Mug")) { try values(mug, room: "", shelf: "mug") }
        let bed = Self.item("Bed", ["location": "[[Areas/Housing/Flat/Flat|Flat]]", "width_cm": 140])
        #expect(try values(bed, width: "wide", room: "Flat", shelf: "") == ["width_cm": ""], "An unchanged link stays")
    }
}
