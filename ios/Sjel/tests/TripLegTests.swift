import SjelKit
import SoundscapeKit
import XCTest
@testable import Sjel

final class TripLegTests: XCTestCase {
    private let note = """
    ---
    type: trip
    ---

    # Dublin

    ## Confirmed Flights

    | Flight | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |
    | --- | --- | --- | --- | --- | --- |
    | ZZ 101 | Hamburg (HAM) | Dublin (DUB) | 2027-01-16T09:15+01:00 | 2027-01-16T09:35+00:00 |  |

    ## Confirmed Trains

    | Train | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |
    | --- | --- | --- | --- | --- | --- |
    | ICE 123 | Köln Hbf | Berlin Hbf | 2026-12-04T08:00:00+01:00 | 2026-12-04T12:30:00+01:00 |  |

    ## Tickets
    - ICE 123 · Ref `ABC123` · Coach 5 Seat 61
    """

    func testParsesFlightAndTrainTablesWithAndWithoutSeconds() {
        let legs = BookedLeg.legs(in: note, tripName: "Dublin", relativePath: "Atlas/Events/Trips/Dublin/Dublin.md")
        XCTAssertEqual(legs.map(\.mode), [.train, .flight])
        let flight = legs.first { $0.mode == .flight }
        XCTAssertEqual(flight?.code, "ZZ 101")
        // 09:15 CET to 09:35 GMT is a 1 h 20 min flight.
        XCTAssertEqual(flight.map { $0.arrives.timeIntervalSince($0.departs) }, 80 * 60)
        XCTAssertEqual(legs.first { $0.mode == .train }?.bookingRef, "ABC123")
    }

    func testMergeAddsAFlightTableBeforeTickets() {
        let existing = """
        # Trip

        ## Tickets
        """
        let leg = ParsedTicketLeg(mode: .flight, code: "ZZ 202", origin: "DUB", destination: "HAM",
                                  departsISO: "2027-01-19T17:25+00:00", arrivesISO: "2027-01-19T19:45+01:00")
        let merged = VaultTripStore.mergeMarkdown(existing: existing, legs: [leg], pdfLink: "")
        let lines = merged.components(separatedBy: "\n")
        let header = lines.firstIndex(of: LegMode.flight.header)
        XCTAssertNotNil(header)
        XCTAssertLessThan(header ?? .max, lines.firstIndex(of: "## Tickets") ?? 0)
        XCTAssertTrue(merged.contains(leg.markdownRow))
        // Merging the same leg again does not duplicate the row.
        XCTAssertEqual(VaultTripStore.mergeMarkdown(existing: merged, legs: [leg], pdfLink: ""), merged)
    }

    func testLiveLogAppendsUnderItsSection() {
        let once = VaultTripStore.appendingLiveLog("# Trip\n\n## Notes\nx\n", line: "- a")
        XCTAssertTrue(once.hasSuffix("## Live log\n\n- a\n"))
        let twice = VaultTripStore.appendingLiveLog(once + "\n## Later\n", line: "- b")
        XCTAssertTrue(twice.contains("- a\n- b\n\n## Later"))
    }

    func testIncompleteLegCannotBeSaved() {
        let leg = ParsedTicketLeg(mode: .flight, code: "ZZ 101", origin: "HAM", destination: "DUB",
                                  departsISO: "2027-01-16T09:15+01:00", arrivesISO: "")
        XCTAssertFalse(leg.hasSchedule)
    }

    func testBoardingPassSemanticsFromAZippedPass() throws {
        let pkpass = try XCTUnwrap(Data(base64Encoded: Self.pkpassFixture))
        let info = try BoardingPass.parse(pkpass: pkpass)
        XCTAssertEqual(info.flightCode, "ZZ 101")
        XCTAssertEqual(info.origin, "HAM")
        XCTAssertEqual(info.destination, "DUB")
        XCTAssertEqual(info.gate, "B12")
        XCTAssertTrue(info.leg.hasSchedule)
        XCTAssertEqual(info.leg.mode, .flight)
    }

    func testBarcodeFallbackWhenThePassHasNoSemantics() throws {
        let bcbp = "M1DOE/JANE            EXYZ123 HAMDUBZZ 0101 016Y012A0001 100"
        let info = try BoardingPass.parse(passJSON: [
            "barcodes": [["message": bcbp]],
            "relevantDate": "2027-01-16T09:15+01:00",
        ])
        XCTAssertEqual(info.flightCode, "ZZ 101")
        XCTAssertEqual(info.origin, "HAM")
        XCTAssertEqual(info.bookingRef, "XYZ123")
        XCTAssertEqual(info.seat, "12A")
        // The barcode has no arrival time, so the import sheet asks for it.
        XCTAssertFalse(info.leg.hasSchedule)
    }

    func testFlightCodeFormat() {
        XCTAssertEqual(BoardingPass.formatFlightCode("ZZ0101"), "ZZ 101")
        XCTAssertEqual(BoardingPass.formatFlightCode("lh 2"), "LH 2")
    }

    func testFlightDelayFromCurrentArrival() {
        let departs = Date(timeIntervalSince1970: 1_000_000)
        let leg = BookedLeg(id: "x", mode: .flight, tripName: "T", noteRelativePath: "T.md", code: "ZZ 101",
                            origin: "HAM", destination: "DUB", departs: departs, arrives: departs.addingTimeInterval(80 * 60),
                            bookingRef: nil, coachSeat: nil, fareType: nil, ticketPDFRelativePath: nil)
        var info = BoardingPass.Info(flightCode: "ZZ 101", origin: "HAM", destination: "DUB")
        info.currentDeparture = departs.addingTimeInterval(25 * 60)
        info.status = "Delayed"
        let status = BoardingPassStore.status(leg: leg, info: info, live: true)
        XCTAssertEqual(status.delayMin, 25)
        XCTAssertEqual(status.expectedArrival, departs.addingTimeInterval(105 * 60))
        XCTAssertFalse(status.cancelled)
    }

    func testTransitReliabilityScoringPrefersDedicatedRailAndFlagsCancelled() {
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        let railLeg = TransitLeg(
            id: "rail-1",
            origin: "Hamburg Hbf",
            destination: "Hamburg-Altona",
            departure: t0,
            arrival: t0.addingTimeInterval(25 * 60),
            lineName: "5",
            product: "tram",
            walking: false,
            cancelled: false,
            departureDelayMin: 0,
            arrivalDelayMin: 0
        )
        let busLeg = TransitLeg(
            id: "bus-1",
            origin: "Hamburg Hbf",
            destination: "HAM",
            departure: t0,
            arrival: t0.addingTimeInterval(25 * 60),
            lineName: "X35",
            product: "bus",
            walking: false,
            cancelled: false,
            departureDelayMin: 0,
            arrivalDelayMin: 0
        )
        let cancelledLeg = TransitLeg(
            id: "re-1",
            origin: "Hamburg Hbf",
            destination: "Bremen Hbf",
            departure: t0,
            arrival: t0.addingTimeInterval(30 * 60),
            lineName: "RE 4",
            product: "regional",
            walking: false,
            cancelled: true,
            departureDelayMin: 0,
            arrivalDelayMin: 0
        )

        let railScored = TransitReliabilityEngine.score(
            legs: [railLeg], congestionFactor: 1.5, closedRoad: "A1 Example bridge",
            arriveBy: t0.addingTimeInterval(40 * 60), confidenceTarget: 90
        )
        let busScored = TransitReliabilityEngine.score(
            legs: [busLeg], congestionFactor: 1.5, closedRoad: "A1 Example bridge",
            arriveBy: t0.addingTimeInterval(40 * 60), confidenceTarget: 90
        )
        let cancelledScored = TransitReliabilityEngine.score(
            legs: [cancelledLeg], congestionFactor: 1.0, closedRoad: nil,
            arriveBy: nil, confidenceTarget: 90
        )

        XCTAssertTrue(railScored.exclusiveTrack)
        XCTAssertFalse(busScored.exclusiveTrack)
        XCTAssertLessThan(railScored.p90Min, busScored.p90Min)
        XCTAssertEqual(busScored.reasons.first, "A1 Example bridge closed · road bus/SEV penalty ×1.5")
        XCTAssertEqual(railScored.meetsDeadline, true)
        XCTAssertEqual(cancelledScored.status, .avoid)
    }

    func testTransitConfigReadsPlacesAndRoad() throws {
        let config = TransitConfig(from: Data("""
        {"homelab":{},"transit":{"places":[{"label":"Home","station":"Hamburg Hbf"},{"label":"Work","station":"Bremen Hbf"}],
         "road":{"highway":"A1","section":"Example bridge","closure_keywords":["example bridge"]}}}
        """.utf8))
        XCTAssertEqual(config.station(for: " home "), "Hamburg Hbf")
        XCTAssertEqual(config.station(for: "Kiel Hbf"), "Kiel Hbf")
        let road = try XCTUnwrap(config.road)
        XCTAssertEqual(road.name, "A1 Example bridge")
        XCTAssertEqual(road.closures?.absoluteString, "https://verkehr.autobahn.de/o/autobahn/A1/services/closure")
        XCTAssertEqual(road.closureKeywords, ["example bridge"])

        let empty = TransitConfig(from: nil)
        XCTAssertTrue(empty.places.isEmpty)
        XCTAssertNil(empty.road)
        XCTAssertEqual(empty.station(for: "Home"), "Home")
        // A test build carries no private values.
        XCTAssertEqual(TransitConfig.current, empty)
    }

    func testTicketParserExtractsDBTextAndICS() {
        let dbText = """
        Auftragsnummer: XY98Z1
        Reisedatum: 14.12.2026
        Super Sparpreis · Wagen 7, Platz 42
        ICE 514 Köln Hbf → München Hbf 08:12 12:45
        """
        let textLegs = TicketParser.parseText(dbText)
        XCTAssertEqual(textLegs.count, 1)
        XCTAssertEqual(textLegs[0].code, "ICE 514")
        XCTAssertEqual(textLegs[0].origin, "Köln Hbf")
        XCTAssertEqual(textLegs[0].destination, "München Hbf")
        XCTAssertEqual(textLegs[0].bookingRef, "XY98Z1")
        XCTAssertEqual(textLegs[0].coachSeat, "Coach 7 Seat 42")
        XCTAssertEqual(textLegs[0].fareType, "Super Sparpreis")

        let ics = """
        BEGIN:VCALENDAR
        BEGIN:VEVENT
        DTSTART:20261215T073000Z
        DTEND:20261215T111500Z
        SUMMARY:ICE 102 Köln Hbf -> Berlin Hbf
        DESCRIPTION:Buchungscode: KLM456\\nWagen 3 Platz 11\\nFlexpreis
        END:VEVENT
        END:VCALENDAR
        """
        let icsLegs = TicketParser.parseICS(ics)
        XCTAssertEqual(icsLegs.count, 1)
        XCTAssertEqual(icsLegs[0].code, "ICE 102")
        XCTAssertEqual(icsLegs[0].bookingRef, "KLM456")
        XCTAssertEqual(icsLegs[0].coachSeat, "Coach 3 Seat 11")
    }

    @MainActor
    func testSoundscapeLiveActivityShouldUpdateThrottlesMinorTimerDrift() {
        let manager = SoundscapeLiveActivityManager()
        let baseEnd = Date(timeIntervalSince1970: 1_760_001_000)
        let stateA = SoundscapeActivityAttributes.ContentState(
            mode: .focus,
            circadianPhase: "Day",
            isPlaying: true,
            sessionEndDate: baseEnd,
            pinnedModes: [.focus, .ocean, .sleep]
        )
        let minorDrift = SoundscapeActivityAttributes.ContentState(
            mode: .focus,
            circadianPhase: "Day",
            isPlaying: true,
            sessionEndDate: baseEnd.addingTimeInterval(0.8),
            pinnedModes: [.focus, .ocean, .sleep]
        )
        let modeChanged = SoundscapeActivityAttributes.ContentState(
            mode: .ocean,
            circadianPhase: "Day",
            isPlaying: true,
            sessionEndDate: baseEnd,
            pinnedModes: [.focus, .ocean, .sleep]
        )
        let pinsChanged = SoundscapeActivityAttributes.ContentState(
            mode: .focus,
            circadianPhase: "Day",
            isPlaying: true,
            sessionEndDate: baseEnd,
            pinnedModes: [.focus, .rain, .sleep]
        )

        XCTAssertFalse(manager.shouldUpdate(old: stateA, new: minorDrift))
        XCTAssertTrue(manager.shouldUpdate(old: stateA, new: modeChanged))
        XCTAssertTrue(manager.shouldUpdate(old: stateA, new: pinsChanged))
    }

    /// A deflated ZIP with `manifest.json` and a `pass.json` that has semantic tags.
    static let pkpassFixture = "UEsDBBQAAAAIAAAAIV5Dv6ajBAAAAAIAAAANAAAAbWFuaWZlc3QuanNvbquuBQBQSwMEFAAAAAgAAAAhXjMA2rKtAAAAGwEAAAkAAABwYXNzLmpzb25tjs0OgjAQBl+F9KqYFqNGbiCJetCLeOFWpeAmQJttMTGEd7f8SIzx+s3MZhuiuNbxS4ljKioDGQgkvtOvCyO0IXOHaIHAi3Nd3gZ4YcNaclvctZ0akhWQP8xOpqIzkoTRXkqF4mhqFAGgkjgJh+A0YG2g4gZk9SNE17ATJEJuhSL63Im46blHvY1LmcvWMd36bDWjzKf0OwkQ4WnLv8HSBnQMph/3oxoyj7TtG1BLAQIUAxQAAAAIAAAAIV5Dv6ajBAAAAAIAAAANAAAAAAAAAAAAAACAAQAAAABtYW5pZmVzdC5qc29uUEsBAhQDFAAAAAgAAAAhXjMA2rKtAAAAGwEAAAkAAAAAAAAAAAAAAIABLwAAAHBhc3MuanNvblBLBQYAAAAAAgACAHIAAAADAQAAAAA="
}
