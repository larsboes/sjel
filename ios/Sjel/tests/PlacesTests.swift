import SjelKit
import XCTest
@testable import Sjel

final class PlacesTests: XCTestCase {
    @MainActor
    func testSavedPlaceKeepsItsIdentityOffline() async throws {
        let server = SampleRecordServer(
            SharedRecord(id: "a", name: "Pier", revision: "1", fields: ["city": "West"]),
            SharedRecord(id: "b", name: "Pier", revision: "1", fields: ["city": "East"])
        )
        let store = server.store()
        try await store.refresh(.places)
        server.set { $0.line = .down }
        let saved = try await SavedPlace.cached("b", in: store)
        let missing = try await SavedPlace.cached("gone", in: store)
        XCTAssertEqual(saved?.city, "East")
        XCTAssertNil(missing)
    }

    func testParsesCoordinatesFromStringAndList() {
        let fromString = SavedPlace.parseCoordinates(.text("50.7374, 7.0982"))
        XCTAssertEqual(fromString?.latitude ?? 0, 50.7374, accuracy: 0.0001)
        XCTAssertEqual(fromString?.longitude ?? 0, 7.0982, accuracy: 0.0001)

        let fromList = SavedPlace.parseCoordinates(.list([.decimal(48.8566), .decimal(2.3522)]))
        XCTAssertEqual(fromList?.latitude ?? 0, 48.8566, accuracy: 0.0001)
        XCTAssertEqual(fromList?.longitude ?? 0, 2.3522, accuracy: 0.0001)

        XCTAssertNil(SavedPlace.parseCoordinates(.text("50.7374, 7.0982, 100")))
        XCTAssertNil(SavedPlace.parseCoordinates(.text("99, 7")))
        XCTAssertNil(SavedPlace.parseCoordinates(.text("not coords")))
        XCTAssertNil(SavedPlace.parseCoordinates(nil))
    }

    func testParsesRecordFieldsAndRejectsNonHTTPURLs() {
        let record = SharedRecord(
            id: "place-1",
            name: "Cafe Nord",
            revision: "1",
            fields: [
                "kind": .text("cafe"),
                "city": .text("Bonn"),
                "country": .text("Germany"),
                "summary": .text("Quiet morning espresso"),
                "coordinates": .text("50.7374, 7.0982"),
                "url": .text("javascript:alert(1)"),
            ],
            text: "Try the filter roast."
        )
        let place = SavedPlace.parse(record)
        XCTAssertEqual(place.name, "Cafe Nord")
        XCTAssertEqual(place.subtitle, "Cafe · Bonn, Germany")
        XCTAssertEqual(place.symbol, "cup.and.saucer.fill")
        XCTAssertNil(place.url)
        XCTAssertNotNil(place.coordinate)
        XCTAssertTrue(place.matches("espresso"))
        XCTAssertTrue(place.matches("bonn"))
        XCTAssertFalse(place.matches("tokyo"))
    }
}
