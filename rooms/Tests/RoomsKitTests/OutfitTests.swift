import Foundation
import SjelKit
import Testing
@testable import RoomsKit

@Suite struct OutfitTests {
    private let clothes = OutfitSample.clothes().map { GearItem($0) }
    private func layer(_ name: String, _ category: String = "clothing") -> OutfitLayer? {
        OutfitLayer(GearItem(SharedRecord(id: "x", name: name, revision: "1", fields: ["category": .text(category)])))
    }

    @Test func namesSayTheLayer() {
        #expect(layer("Rain Jacket") == .outer && layer("Regenjacke") == .outer)
        #expect(layer("T-Shirt blue") == .top && layer("Sweatshirt") == .middle && layer("Leinenhemd") == .top)
        #expect(layer("Swim Shorts") == .bottom && layer("Capri Trousers") == .bottom && layer("Baseball Cap") == .head)
        #expect(layer("Anything", "footwear") == .shoes && layer("Scarf") == .extra)
        #expect(layer("Running Socks") == nil && layer("Desk Lamp", "home") == nil)
    }

    @Test func thePiecesWornMostGetTheirPhotoFirst() {
        let items = Dictionary(uniqueKeysWithValues: clothes.map { ($0.id, $0) })
        let set = Outfit(SharedRecord(id: "o", name: "Pier", revision: "1", fields: ["pieces": .words(["dark-jeans", "white-sneakers"]), "worn": .words(["2026-01-01"])]), items: items)
        var gear = clothes
        gear[0] = GearItem(gear[0].record, photoURL: URL(filePath: "/shirt.jpg"))
        gear.append(GearItem(SharedRecord(id: "wish", name: "Silk Shirt", revision: "1", fields: ["category": "clothing", "status": "wishlist"])))
        let names = Outfit.withoutPhoto(gear, outfits: [set]).map(\.name)
        #expect(names.prefix(3) == ["Dark Jeans", "White Sneakers", "Beanie"])
        #expect(!names.contains("Linen Shirt") && !names.contains("Silk Shirt") && !names.contains("Running Socks"))
    }

    @Test func aSuggestionFitsTheDay() throws {
        let advisor = OutfitAdvisor(clothes, outfits: [])
        let cold = try #require(advisor.suggest(.cold, rain: true)), warm = try #require(advisor.suggest(.warm))
        #expect(cold.pieces.compactMap { OutfitLayer($0) } == [.top, .middle, .outer, .bottom, .shoes])
        #expect(cold.pieces.contains { $0.name == "Rain Jacket" } && cold.reasons.contains("A jacket for the rain"))
        #expect(warm.pieces.contains { $0.name == "Swim Shorts" } && warm.pieces.count == 3)
        #expect(!cold.pieces.contains { $0.name == "Swim Shorts" })
        // At most one strong colour in each set, and the next turn shows other pieces.
        for turn in 0..<8 {
            let set = try #require(advisor.suggest(.mild, turn: turn))
            #expect(Set(set.pieces.compactMap(OutfitAdvisor.strongColour)).count <= 1)
        }
        #expect(advisor.suggest(.cold, turn: 1)?.pieces != advisor.suggest(.cold)?.pieces)
        #expect(OutfitAdvisor([], outfits: []).suggest(.mild) == nil)
    }

    @Test func wornPiecesRestAndADayCountsOnce() throws {
        let now = try #require(PlanDate.day("2026-05-10")), items = Dictionary(uniqueKeysWithValues: clothes.map { ($0.id, $0) })
        let record = SharedRecord(id: "a", name: "Work", revision: "1", fields: ["pieces": .words(["white-sneakers", "linen-shirt", "gone", "dark-jeans"]), "planned": "2026-05-10", "worn": .words(["2026-05-08"])])
        let outfit = Outfit(record, items: items)
        #expect(outfit.pieces.map(\.id) == ["linen-shirt", "dark-jeans", "white-sneakers"] && outfit.missing == 1)
        #expect(outfit.wearing(now) == ["worn": .words(["2026-05-08", "2026-05-10"]), "planned": .text("")])
        let next = try #require(OutfitAdvisor(clothes, outfits: [outfit]).suggest(.mild, now: now))
        #expect(!next.pieces.contains { ["linen-shirt", "dark-jeans", "white-sneakers"].contains($0.id) })
        #expect(next.reasons.contains("Nothing from the last week"))
    }
}
