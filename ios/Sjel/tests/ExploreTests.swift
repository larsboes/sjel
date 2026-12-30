import SjelKit
import XCTest
@testable import Sjel

@MainActor final class ExploreTests: XCTestCase {
    func testStopsYearsAndRelatedRecords() throws {
        let copy = try ExploreSnapshot.read(ExploreSnapshot.sample(), askedAt: nil)
        XCTAssertEqual(copy.years, [2025, 2024, 2023])
        XCTAssertEqual(copy.results(year: 2024, search: "cafe").map(\.id), ["place:cafe"])
        XCTAssertTrue(copy.results(year: 2023, search: "coast").isEmpty)
        XCTAssertEqual(copy.results(year: 2025, search: "tide").map(\.id), ["film:tide"])
        XCTAssertEqual(copy.connections("place:cafe").count, 2)
        XCTAssertNil(copy.nodes["place:museum"]?.coordinate)
        let pins = ExplorePins(copy: copy, results: [], path: ["film:tide"])
        XCTAssertEqual(pins.markers.map(\.id), ["place:pier", "place:cafe", "place:hill", "footage:bay"])
        XCTAssertEqual(pins.markers.compactMap(\.order), [1, 2, 3])
        XCTAssertEqual(pins.segments.count, 2)
        let day = ExplorePins(copy: copy, results: [], path: ["trip:coast"], day: "2025-05-05")
        XCTAssertEqual(day.markers.map(\.id), ["place:cafe"])
    }

    func testOnlyExplicitMeetingsCanLocatePeople() throws {
        let data = ExploreSnapshot.sample(people: true)
        XCTAssertThrowsError(try ExploreSnapshot.read(data, askedAt: nil))
        let copy = try ExploreSnapshot.decode(data, people: true)
        XCTAssertThrowsError(try copy.kept(over: nil, data: data))
        XCTAssertEqual(copy.connections("person:guest").count, 1)
        XCTAssertTrue(ExplorePins(copy: copy, results: [], path: ["person:guest"]).markers.isEmpty)
        let broken = Data(#"{"schema":1,"saved_at":0,"nodes":[],"links":[{"from":"trip:x","to":"person:y","label":"A","relation":"reference"}]}"#.utf8)
        XCTAssertThrowsError(try ExploreSnapshot.read(broken, askedAt: nil))
    }

    func testCopyContainsOnlyTravelAndKeepsReturnLinks() throws {
        let raw = String(decoding: ExploreSnapshot.sample(), as: UTF8.self)
        let data = Data(raw.replacingOccurrences(of: "{\"schema\":1", with: "{\"unused\":true,\"schema\":1").utf8)
        let copy = try ExploreSnapshot.read(data, askedAt: .now)
        let file = try copy.kept(over: nil, data: data).file
        XCTAssertFalse(String(decoding: file, as: UTF8.self).contains("unused"))
        let offline = try ExploreSnapshot.read(file, askedAt: nil)
        XCTAssertEqual(offline.connections("place:cafe").count, 2)
        XCTAssertEqual(offline.stops("trip:coast").map(\.to), ["place:pier", "place:cafe", "place:hill"])
    }

    func testSuggestionsAndCorrectionsStayOutOfOfflineCopy() throws {
        let data = ExploreSnapshot.sample()
        let copy = try ExploreSnapshot.read(data, askedAt: .now)
        let film = try XCTUnwrap(copy.nodes["film:tide"])
        let place = try XCTUnwrap(copy.nodes["place:pier"])
        let trip = try XCTUnwrap(copy.nodes["trip:coast"])
        XCTAssertEqual(copy.suggestions.map(\.to), [place.id])
        let add = try XCTUnwrap(copy.edit(place, film))
        XCTAssertEqual(add, ExploreEdit(from: film.id, to: place.id, relation: "film", revision: 0, active: true))
        let remove = try XCTUnwrap(copy.edit(trip, film))
        XCTAssertEqual(remove.revision, 4)
        XCTAssertFalse(remove.active)
        XCTAssertFalse(copy.canSend(remove.reversed(at: 5)))
        XCTAssertEqual(copy.edit(place, trip)?.relation, "savedPlace")
        XCTAssertNil(copy.edit(trip, trip))
        let offline = try ExploreSnapshot.read(copy.kept(over: nil, data: data).file, askedAt: nil)
        XCTAssertTrue(offline.suggestions.isEmpty)
        XCTAssertNil(offline.edit(place, film))
        let old = try ExploreSnapshot.read(ExploreSnapshot.sample(at: .now - 90_000), askedAt: .now)
        XCTAssertFalse(old.canSend(add))
    }

    func testApproximateDestinationDoesNotChangeTheRoute() throws {
        let copy = try ExploreSnapshot.read(ExploreSnapshot.sample(), askedAt: nil)
        let pins = ExplorePins(copy: copy, results: [], path: ["trip:winter"])
        XCTAssertEqual(pins.markers.map(\.id), ["place:cafe", "destination:region"])
        XCTAssertNil(pins.markers.last?.order)
        XCTAssertTrue(pins.segments.isEmpty)
        XCTAssertEqual(copy.connections("destination:region").first?.source, "Trip title")
    }

    func testFilmPlanAndNearbyCityAreNotStops() throws {
        let data = String(decoding: ExploreSnapshot.sample(), as: UTF8.self)
            .replacingOccurrences(of: #""relation":"footage""#, with: #""relation":"mapArea","inferred":true"#)
        let copy = try ExploreSnapshot.read(Data(data.utf8), askedAt: nil)
        let pins = ExplorePins(copy: copy, results: [], path: ["trip:coast"])
        XCTAssertEqual(pins.markers.last?.id, "footage:bay")
        XCTAssertNil(pins.markers.last?.order)
        XCTAssertEqual(pins.segments.count, 2)
        let area = ExplorePins(copy: copy, results: [], path: ["footage:bay"])
        XCTAssertEqual(area.markers.map(\.id), ["footage:bay", "destination:region"])
        XCTAssertTrue(area.segments.isEmpty)
    }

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

    func testMissingPositionSplitsItinerary() throws {
        let data = String(decoding: ExploreSnapshot.sample(), as: UTF8.self).replacingOccurrences(of: "38.72", with: "380")
        let copy = try ExploreSnapshot.read(Data(data.utf8), askedAt: nil)
        let pins = ExplorePins(copy: copy, results: [], path: ["trip:coast"])
        XCTAssertEqual(pins.markers.compactMap(\.order), [1, 3])
        XCTAssertTrue(pins.segments.isEmpty)
    }
}
