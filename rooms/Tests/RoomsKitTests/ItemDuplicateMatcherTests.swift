import Foundation
import RoomsKit
import SjelKit
import Testing

struct ItemDuplicateMatcherTests {
    private func item(_ name: String, brand: String = "", color: String = "", barcode: String = "") -> GearItem {
        sampleItem(name, ["brand": .text(brand), "color": .text(color), "barcode": .text(barcode)])
    }

    private func names(_ matches: [ItemDuplicate]) -> [String] { matches.map(\.item.name) }

    @Test func aCodeBeatsANameAndADifferentCodeRulesASimilarNameOut() {
        let matcher = ItemDuplicateMatcher(items: [item("Drill"), item("Bohrmaschine", barcode: "123"), item("Drill Case", barcode: "999")])
        let found = matcher.matches(name: "drill", barcode: "123")
        #expect(names(found) == ["Bohrmaschine", "Drill"])
        #expect(found.map(\.reason) == [.sameCode, .sameName])
    }

    @Test func similarNamesMatchAcrossLanguagesAndWordOrder() {
        let matcher = ItemDuplicateMatcher(items: [item("Desk Lamp"), item("Regal Flur"), item("Bedside Rug")])
        #expect(names(matcher.matches(name: "Lamp")) == ["Desk Lamp"])
        #expect(names(matcher.matches(name: "Flur Shelf")) == ["Regal Flur"])
        #expect(matcher.matches(name: "Bed").isEmpty, "a bedside rug is not a bed")
        #expect(matcher.matches(name: "").isEmpty)
    }

    @Test func differentColoursAndBrandsAreDifferentItems() {
        let matcher = ItemDuplicateMatcher(items: [item("Black Shirt"), item("Shirt", brand: "Acme", color: "Navy")])
        #expect(matcher.matches(name: "White Shirt").isEmpty)
        #expect(names(matcher.matches(name: "Shirt", brand: "Acme")) == ["Shirt", "Black Shirt"])
        #expect(names(matcher.matches(name: "Black Shirt")) == ["Black Shirt"])
        #expect(matcher.matches(name: "Navy Shirt Slim", brand: "Other").isEmpty)
    }

    @Test func storageNamesAreRecognizedInBothLanguages() {
        #expect(RoomObjectMatcher.isStorage("Bücherregal Flur"))
        #expect(RoomObjectMatcher.isStorage("Hall Shelf"))
        #expect(!RoomObjectMatcher.isStorage("Desk Lamp"))
    }
}
