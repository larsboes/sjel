import Foundation
@testable import SjelKit
import Testing

/// The answer that the web app tests too. A change of the contract fails on both sides.
private let fixture = URL(filePath: #filePath).appending(path: "../../../../web/test/offline-trip-v1.json").standardizedFileURL
private let berlin = TimeZone(identifier: "Europe/Berlin")!, lisbon = TimeZone(identifier: "Europe/Lisbon")!

private func at(_ text: String) -> Date { TripDate.parse(text)! }

/// An answer with one trip from 1 to 3 May 2030.
private func answer(schema: Int = 1, format: Int = 1, zone: String = "Europe/Berlin", notes: String = "", loose: [String] = [],
                    places: [String: Any] = [:], days: [[[String: Any]]]) -> Data {
    let plan: [String: Any] = [
        "format": format, "title": "Sample", "timezone": zone, "start": "2030-05-01", "end": "2030-05-0\(days.count)", "notes": notes, "new_field": ["x": 1],
        "days": days.enumerated().map { ["date": "2030-05-0\($0 + 1)", "title": "", "notes": "", "items": $1] as [String: Any] },
    ]
    return try! JSONSerialization.data(withJSONObject: [
        "schema": schema, "saved_at": 1_901_275_200_000, "more": true,
        "trip": ["id": "t", "revision": 1, "plan": plan, "places": places, "loose": loose] as [String: Any],
    ])
}
private func trip(_ data: Data) throws -> HomelabTrip { try #require(try TripCopy.read(data).trip) }
private func train(_ id: String = "a", _ values: [String: Any] = [:]) -> [String: Any] {
    ["id": id, "kind": "transport", "title": "ICE 100", "location": "Alpha", "destination": "Beta"].merging(values) { $1 }
}
private func ticket(_ code: String = "ICE 100", _ departs: String = "2030-05-01T09:40+02:00", note: String = "Ticket.md") -> BookedLeg {
    BookedLeg(id: "ticket", mode: .train, tripName: "Ticket", noteRelativePath: note, code: code, origin: "Alpha", destination: "Beta",
              departs: at(departs), arrives: at(departs).addingTimeInterval(7200), coachSeat: "Coach 7 Seat 42", ticketPDFRelativePath: "a.pdf")
}

@Suite struct HomelabTripTests {
    @Test func readsTheSharedContract() throws {
        let copy = try TripCopy.read(Data(contentsOf: fixture))
        let trip = try #require(copy.trip), plan = trip.plan
        #expect(copy.savedAt == at("2030-04-01T12:00Z"))
        #expect(plan.title == "Lumen Bay in May")
        #expect(trip.revision == 0)
        #expect(trip.locked == nil)
        #expect(plan.start == at("2030-05-01T00:00+02:00"))
        #expect(plan.end == at("2030-05-03T00:00+02:00"))
        #expect(plan.days.map(\.title) == ["Harbour", nil, nil])
        #expect(plan.days[0].stops.map(\.name) == ["Harbour Museum", "Old Lighthouse"])
        #expect(plan.days[0].stops[0].latitude == 10.5)
        #expect(plan.days[0].stops[0].longitude == -20.25)
        #expect(!plan.days[0].stops[1].hasCoordinates)
        // The notes name times. The items have none, so none shows.
        #expect(plan.days[0].stops.allSatisfy { $0.time.isUnknown })
        #expect(plan.pinned.map(\.name) == ["Pier Hotel"])
        #expect(trip.legs.isEmpty)
        // The old note of an imported trip is known by its path.
        #expect(TripPlan.recordID("Atlas/Events/Trips/Lumen Bay/Lumen Bay.md") == trip.id)
    }

    @Test func readsTimesOnTheClockOfEachEnd() throws {
        let trip = try trip(answer(days: [
            [train("out", ["title": "Flight ZZ 101", "time": "10:35", "end_time": "12:50", "end_timezone": "Europe/Lisbon"])],
            [train("night", ["title": "Flight ZZ 200", "time": "23:00", "end_time": "07:00", "end_days": 1, "timezone": "America/New_York", "end_timezone": "Europe/Berlin"])],
            [],
        ]))
        #expect(trip.legs.map(\.time.starts) == [at("2030-05-01T10:35+02:00"), at("2030-05-02T23:00-04:00")])
        #expect(trip.legs.map(\.time.ends) == [at("2030-05-01T12:50+01:00"), at("2030-05-03T07:00+02:00")])
        // The plan puts the second flight on 2 May. In Berlin it is already 3 May.
        #expect(trip.legs[1].day == trip.plan.days[1].date)
        #expect(trip.legs.map(\.mode) == [.flight, .flight])
        #expect(trip.legs[0].booked?.code == "ZZ 101")
        #expect(trip.legs[0].booked?.noteRelativePath == nil)
    }

    @Test func namesAClockOnlyWhenItDiffers() {
        func text(_ time: TripTime, _ device: TimeZone) -> String { (time.text(device: device) ?? "").replacing("\u{202F}", with: " ") }
        func clock(_ date: String, _ zone: TimeZone) -> String {
            TripTime.style(.dateTime.hour().minute(), zone).format(at(date)).replacing("\u{202F}", with: " ")
        }
        let ride = TripTime(starts: at("2030-05-01T09:40+01:00"), ends: at("2030-05-01T12:10+01:00"), startZone: lisbon, endZone: lisbon)
        let nine = clock("2030-05-01T09:40+01:00", lisbon), noon = clock("2030-05-01T12:10+01:00", lisbon)
        #expect(text(ride, lisbon) == "\(nine) – \(noon)")
        #expect(text(ride, berlin) == "\(nine) – \(noon) Lisbon")
        let flight = TripTime(starts: at("2030-05-01T09:40+02:00"), ends: at("2030-05-01T12:10+01:00"), startZone: berlin, endZone: lisbon)
        #expect(text(flight, berlin) == "\(nine) Berlin – \(noon) Lisbon")
        #expect(text(TripTime(starts: ride.starts, startZone: lisbon), berlin) == "\(nine) Lisbon")
        #expect(text(TripTime(starts: ride.starts, startZone: TimeZone(secondsFromGMT: 3600)), berlin) == "\(nine) GMT+1")
        #expect(TripTime().text() == nil)
        let night = TripTime(starts: at("2030-05-01T22:00+02:00"), ends: at("2030-05-02T06:00+02:00"), startZone: berlin, endZone: berlin)
        #expect(night.endText(device: berlin)?.hasPrefix(TripTime.style(.dateTime.weekday(.abbreviated), berlin).format(night.ends!)) == true)
    }

    @Test func neverInventsATime() throws {
        let trip = try trip(answer(days: [
            [train("none", ["minutes": 280]), train("start", ["title": "Bus to the lakes", "time": "10:00"]), train("bad", ["title": "Ferry", "time": "25:00"]),
             train("zone", ["title": "Boat", "time": "11:00", "timezone": "Nowhere/City"])],
        ]))
        let legs = Dictionary(uniqueKeysWithValues: trip.legs.map { ($0.id, $0) })
        #expect(legs["t/none"]?.time.isUnknown == true)
        #expect(legs["t/none"]?.minutes == 280)
        #expect(legs["t/start"]?.time.starts != nil)
        #expect(legs["t/start"]?.time.ends == nil)
        #expect(legs["t/bad"]?.time.isUnknown == true)
        #expect(legs["t/zone"]?.time.isUnknown == true)
        // Without both times Sjel cannot track it. A bus and a ferry get no train symbol.
        #expect(trip.legs.allSatisfy { $0.booked == nil })
        #expect(legs["t/start"]?.mode == nil)
        // The first leg is next until the bus leaves, the others until the day ends.
        #expect(trip.legs.next(now: at("2030-05-01T08:00+02:00"))?.id == "t/none")
        #expect(trip.legs.next(now: at("2030-05-01T10:30+02:00"))?.id == "t/bad")
        #expect(trip.legs.next(now: at("2030-05-02T00:30+02:00")) == nil)
    }

    @Test func showsTheStayOfEachNightAndLeavesAlternativesOut() throws {
        let stay: [String: Any] = ["id": "s", "kind": "stay", "place_id": "h", "time": "15:00", "end_time": "11:00", "end_days": 2]
        let places: [String: Any] = ["h": ["name": "Pier Hotel", "kind": "hotel", "lat": 1.5, "lon": 2.5], "x": ["name": "Other Hotel", "kind": "hotel"]]
        let trip = try trip(answer(loose: ["x"], places: places, days: [
            [train("a", ["time": "09:00", "end_time": "10:00"]), stay, train("b", ["title": "Tram", "alternative_to": "a"])],
            [["id": "1", "kind": "activity", "title": "Lunch", "place_id": "h"], ["id": "2", "kind": "activity", "title": "Lunch"],
             ["id": "3", "kind": "note", "title": "Bring", "notes": "Jacket"]],
            [],
        ]))
        let days = trip.plan.days
        #expect(days.map(\.wakesAt?.summary) == [nil, "Night 2 of 2", "Check-out 11:00"])
        #expect(days.map(\.sleepsAt?.summary) == ["Night 1 of 2 · check-in 15:00", "Night 2 of 2", nil])
        #expect(days[1].stays.count == 1)
        #expect(days[1].stops.map(\.name) == ["Lunch", "Lunch (2)"])
        #expect(days[1].notes == ["Bring: Jacket"])
        #expect(trip.legs.map(\.title) == ["ICE 100"])
        #expect(trip.legs[0].stay == "Pier Hotel")
        // An unscheduled hotel is only an idea while the plan has stays.
        #expect(trip.plan.pinned.isEmpty)
    }

    @Test func keepsTheTablesOfAnImportedTrip() throws {
        let table = "\(LegMode.train.header)\n|---|---|---|---|---|---|\n| ICE 100 | Alpha | Beta | 2030-05-01T09:40+02:00 | 2030-05-01T12:10+02:00 | |\n"
            + "| ICE 200 | Beta | Alpha | 2030-05-02T09:40+02:00 | 2030-05-02T12:10+02:00 | |\n"
        let trip = try trip(answer(notes: table, days: [[train("a", ["time": "10:40", "end_time": "13:10"])], []]))
        // The item is newer than the table, so the same train on the same day is there once.
        #expect(trip.legs.map(\.code) == ["ICE 100", "ICE 200"])
        #expect(trip.legs[0].time.starts == at("2030-05-01T10:40+02:00"))
        #expect(trip.legs.allSatisfy { $0.booked?.noteRelativePath == nil })
    }

    @Test func mergesTicketsWithoutShowingAJourneyTwice() throws {
        let legs = try trip(answer(days: [[train("a", ["time": "09:40", "end_time": "12:10"])], [train("b", ["title": "ICE 300"])]])).legs
        let old = ticket("ICE 900", "2030-05-01T18:00+02:00", note: "Old.md")
        let other = ticket("RE 5", "2030-05-03T08:00+02:00")
        let merged = TripLeg.merged(legs, tickets: [ticket(), old, other], oldNote: "Old.md")
        #expect(merged.map(\.code) == ["ICE 100", "ICE 300", "RE 5"])
        // The ticket lends its PDF and seat. The leg stays the one of the homelab, which has no note to write to.
        #expect(merged[0].booked?.ticketPDFRelativePath == "a.pdf")
        #expect(merged[0].booked?.coachSeat == "Coach 7 Seat 42")
        #expect(merged[0].booked?.noteRelativePath == nil)
        #expect(merged[2].booked?.noteRelativePath == "Ticket.md")
        // An imported ticket knows the time that the homelab does not. The old note must not fill it in.
        let known = ticket("ICE300", "2030-05-02T07:00+02:00")
        #expect(TripLeg.merged(legs, tickets: [known], oldNote: "Old.md")[1].time.starts == known.departs)
        #expect(TripLeg.merged(legs, tickets: [ticket("ICE 300", "2030-05-02T07:00+02:00", note: "Old.md")], oldNote: "Old.md")[1].time.isUnknown)
        #expect(TripLeg.merged([], tickets: [other], oldNote: nil).map(\.code) == ["RE 5"])
    }

    @Test func thePhaseFollowsTheTripsOwnClock() throws {
        let plan = try trip(answer(zone: "Asia/Tokyo", days: [[], []])).plan
        #expect(plan.phase(now: at("2030-04-30T14:59Z")) == .upcoming(days: 1))
        #expect(plan.phase(now: at("2030-04-30T15:00Z")) == .running)
        #expect(plan.phase(now: at("2030-05-02T15:00Z")) == .past)
    }
}

@Suite struct TripDayTests {
    private let places: [String: Any] = Dictionary(uniqueKeysWithValues: ["Hotel", "Inn", "A", "B", "C"].enumerated().map { index, name in
        (name, ["name": name, "kind": index < 2 ? "hotel" : "sight", "lat": 1 + Double(index) / 100, "lon": 2.0])
    })
    private func stop(_ name: String, _ time: String? = nil) -> [String: Any] {
        ["id": name, "kind": "activity", "place_id": name].merging(time.map { ["time": $0] } ?? [:]) { $1 }
    }
    private func stay(_ name: String, nights: Int) -> [String: Any] { ["id": name, "kind": "stay", "place_id": name, "end_time": "11:00", "end_days": nights] }

    /// The rows of a day with a way for each pair that is looked up.
    private func rows(_ trip: HomelabTrip, _ index: Int, arrival: String? = nil, departure: String? = nil, order: [String]? = nil) -> [String] {
        let day = trip.plan.days[index]
        func station(_ name: String?) -> RoutePoint? { name.map { RoutePoint(name: $0, latitude: 1, longitude: 2) } }
        var outline = DayOutline(plan: trip.plan, day: day, legs: trip.legs.filter { $0.day == day.date })
            .with(arrival: station(arrival), departure: station(departure))
        if let order { outline = outline.reordered(order) }
        let routes = outline.ways.map { TripRoute(from: outline.entries[$0.from].point!, to: outline.entries[$0.to].point!, steps: [], minutes: 5) }
        return outline.rows(Dictionary(routes.map { ($0.id, $0) }) { first, _ in first }).map { row in
            let text = switch row.content {
            case .leg(let leg): leg.title
            case .stop(let stop, let number): "\(number) \(stop.name)"
            case .stay(let stay): [stay.name, stay.summary].compactMap { $0 }.joined(separator: ", ")
            case .station(let point): "station \(point.name)"
            }
            return row.route == nil ? text : "\(row.routeStart.map { "from \($0) " } ?? "")> \(text)"
        }
    }

    @Test func aMixedDayGoesInTimeOrder() throws {
        let middle = [train("late", ["title": "ICE 9", "time": "21:32", "end_time": "22:50"]), stop("B", "14:00"), stop("C"), stop("A", "09:30"),
                      ["id": "lunch", "kind": "activity", "title": "Lunch"], stay("Inn", nights: 1)]
        let trip = try trip(answer(places: places, days: [[stay("Hotel", nights: 1)], middle, []]))
        // C has no time and stays behind B, and the lunch behind A. The check-out is first and the night's stay last.
        // The late train cuts the way to the inn, and the way to B starts at A, not at the lunch without coordinates.
        #expect(rows(trip, 1) == ["Hotel, Check-out 11:00", "> 1 A", "2 Lunch", "from A > 3 B", "> 4 C", "ICE 9", "Inn, Night 1 of 1"])
    }

    @Test func aLegInTheMiddleCutsTheWay() throws {
        let day = [stop("A", "09:00"), train("a", ["title": "Ferry"]), stop("B"), stop("C", "15:00")]
        let midday = try trip(answer(places: places, days: [[stay("Hotel", nights: 2)], day, []]))
        // The same stay is at both ends. Its details are at the end, and the start shows only for the way from it.
        #expect(rows(midday, 1) == ["Hotel", "> 1 A", "Ferry", "2 B", "> 3 C", "> Hotel, Night 2 of 2"])
        // A day that starts with a leg needs no row for the stay before it.
        let early = try trip(answer(places: places, days: [[stay("Hotel", nights: 2)], [train("a", ["time": "07:00"]), stop("B", "09:00")], []]))
        #expect(rows(early, 1) == ["ICE 100", "1 B", "> Hotel, Night 2 of 2"])
    }

    @Test func theWayStartsAndEndsAtTheStationsOfTheTrip() throws {
        let trip = try trip(answer(places: places, days: [
            [stop("A", "20:00"), train("out", ["time": "10:00", "end_time": "12:00"]), stop("B", "07:00"), stay("Hotel", nights: 1)],
            [train("back", ["title": "ICE 200", "time": "18:00", "end_time": "20:00"]), stop("C", "12:00")],
        ]))
        // B is before the train, so no way leads from the station back to it.
        #expect(rows(trip, 0, arrival: "Beta") == ["1 B", "ICE 100", "station Beta", "> 2 A", "> Hotel, Night 1 of 1"])
        #expect(rows(trip, 1, departure: "Alpha") == ["Hotel, Check-out 11:00", "> 1 C", "> station Alpha", "ICE 200"])
        let outline = DayOutline(plan: trip.plan, day: trip.plan.days[1], legs: trip.legs.filter { $0.day == trip.plan.days[1].date })
        #expect(outline.departure?.title == "ICE 200")
        #expect(outline.arrival == nil)
    }

    @Test func aDayWithoutTimesKeepsThePlan() throws {
        let plain = try trip(answer(places: places, days: [[stay("Hotel", nights: 2)], [stop("C"), train("a", ["title": "Ferry"]), stop("A")], []]))
        #expect(rows(plain, 1) == ["Hotel", "> 1 C", "Ferry", "2 A", "> Hotel, Night 2 of 2"])
        // A leg from a table has no place between stops without a time, so it heads the day and cuts nothing.
        let table = "\(LegMode.train.header)\n|---|---|---|---|---|---|\n| ICE 5 | Alpha | Beta | 2030-05-02T09:40+02:00 | 2030-05-02T12:10+02:00 | |\n"
        let imported = try trip(answer(notes: table, places: places, days: [[stay("Hotel", nights: 2)], [stop("C"), stop("A")], []]))
        #expect(rows(imported, 1) == ["ICE 5", "Hotel", "> 1 C", "> 2 A", "> Hotel, Night 2 of 2"])
        // With one known time, the leg goes in time order.
        let timed = try trip(answer(notes: table, places: places, days: [[stay("Hotel", nights: 2)], [stop("C", "08:00"), stop("A")], []]))
        #expect(rows(timed, 1) == ["Hotel", "> 1 C", "> 2 A", "ICE 5", "Hotel, Night 2 of 2"])
    }

    @Test func aShorterOrderNeedsStopsThatCanMove() throws {
        func outline(_ items: [[String: Any]]) throws -> DayOutline {
            let trip = try trip(answer(places: places, days: [[stay("Hotel", nights: 2)], items, []]))
            return DayOutline(plan: trip.plan, day: trip.plan.days[1], legs: trip.legs)
        }
        // The places are on one line from the hotel: Inn, A, B, C. This order goes there and back twice.
        let detour = [stop("C"), stop("Inn"), stop("B"), stop("A")]
        let order = try #require(try outline(detour).shorterOrder)
        #expect(Set(order) == ["C", "Inn", "B", "A"])
        #expect(try outline(detour).reordered(order).entries.compactMap { $0.stop?.name } == order)
        #expect(try outline([stop("C", "09:00")] + detour.dropFirst()).shorterOrder == nil)
        #expect(try outline([detour[0], train("a", ["title": "Ferry"])] + detour.dropFirst()).shorterOrder == nil)
    }

    @Test func aLegWithoutATimeIsNextInTheSameOrder() throws {
        // The ferry stands before the stop at 15:00, so the train at 09:00 comes first in the day and as the next leg.
        let trip = try trip(answer(places: places, days: [[train("f", ["title": "Ferry"]), stop("A", "15:00"), train("t", ["time": "09:00", "end_time": "10:00"])]]))
        #expect(trip.legs.map(\.title) == ["ICE 100", "Ferry"])
        #expect(rows(trip, 0).filter { !$0.contains("A") } == ["ICE 100", "Ferry"])
        // An imported ticket that knows the time of a leg keeps the place of that leg.
        let known = ticket("Ferry", "2030-05-01T16:00+02:00")
        #expect(TripLeg.withTickets(trip.legs, [known], oldNote: nil).last?.order == 0)
    }
}

@Suite struct SavedTripTests {
    private let folder = URL.temporaryDirectory.appending(path: "trip-copy-\(UUID())")
    private var file: URL { folder.appending(path: "trip.json") }
    private let good = answer(days: [[]])

    @Test func keepsTheWholeAnswerForTheNextLaunch() async throws {
        let server = SampleTripServer(.answers(status: 200, good))
        #expect(await server.store(folder: folder).saved() == nil)
        let copy = try await server.store(folder: folder).refresh()
        #expect(copy.trip?.plan.title == "Sample")
        #expect(try Data(contentsOf: file) == good)
        server.set(.down)
        #expect(await server.store(folder: folder).saved() == copy)
    }

    @Test func firstUseWithoutAConnectionHasNoTrip() async {
        let store = SampleTripServer(.down).store(folder: folder)
        await #expect(throws: HomelabFailure.unreachable) { try await store.refresh() }
        #expect(await store.saved() == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aLostConnectionKeepsTheCopyAndReconnectionReplacesIt() async throws {
        let server = SampleTripServer(.answers(status: 200, good)), store = server.store(folder: folder)
        let first = try await store.refresh()
        let page = Data("<html>Sign in to the hotel network</html>".utf8)
        for line in [SampleTripServer.Line.down, .answers(status: 502, good), .answers(status: 200, page)] {
            server.set(line)
            await #expect(throws: HomelabFailure.unreachable) { try await store.refresh() }
            #expect(await store.saved() == first)
        }
        server.set(.answers(status: 200, answer(days: [[], []])))
        #expect(try await store.refresh().trip?.plan.days.count == 2)
    }

    @Test func anUnknownVersionKeepsTheCopy() async throws {
        let server = SampleTripServer(.answers(status: 200, good)), store = server.store(folder: folder)
        let first = try await store.refresh()
        let noTrip = Data(#"{"schema": 1, "saved_at": 1}"#.utf8), words = Data(#"{"schema": "1", "saved_at": 1, "trip": null}"#.utf8)
        for data in [answer(schema: 2, days: [[]]), answer(format: 2, days: [[]]), answer(days: []), answer(zone: "Nowhere/City", days: [[]]), noTrip, words] {
            server.set(.answers(status: 200, data))
            await #expect(throws: HomelabFailure.unsupported) { try await store.refresh() }
            #expect(await store.saved() == first)
            #expect(try Data(contentsOf: file) == good)
        }
    }

    @Test func lostAccessDeletesTheCopy() async throws {
        let server = SampleTripServer(.answers(status: 200, good)), store = server.store(folder: folder)
        _ = try await store.refresh()
        server.set(.answers(status: 403, Data()))
        await #expect(throws: HomelabFailure.noAccess) { try await store.refresh() }
        #expect(await store.saved() == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func noTripReplacesThePreviousOne() async throws {
        let server = SampleTripServer(.answers(status: 200, good)), store = server.store(folder: folder)
        _ = try await store.refresh()
        server.set(.answers(status: 200, Data(#"{"schema": 1, "saved_at": 1901275200000, "trip": null}"#.utf8)))
        #expect(try await store.refresh().trip == nil)
        let later = try #require(await server.store(folder: folder).saved())
        #expect(later.trip == nil)
    }
}

@Suite struct TripLegTests {
    /// Rows of a ticket without an arrival count on the Mac.
    @Test func aRowWithoutAnArrivalShowsNone() throws {
        let row = "\(LegMode.train.header)\n|---|---|---|---|---|---|\n| ICE 7 | Alpha | Beta | 2030-05-01T09:40+02:00 | | |\n"
        let leg = TripLeg(try #require(BookedLeg.legs(in: row, tripName: "T", relativePath: "T.md", allowsMissingArrival: true).first))
        #expect(leg.time.starts != nil)
        #expect(leg.time.ends == nil)
        #expect(leg.headline(now: at("2030-05-01T09:41+02:00")) == "Under way")
        #expect(leg.headline(now: at("2030-05-01T09:00+02:00")) == "Leaves in 40 min")
    }

    @Test func theNextDepartureNeedsATime() throws {
        let legs = try trip(answer(days: [[train("a", ["time": "09:40", "end_time": "12:10"])], [train("b", ["title": "Ferry"])],
                                          [train("c", ["title": "Bus", "time": "08:00"])]])).legs
        let under = at("2030-05-01T10:00+02:00")
        // The train is under way, so it is next in Trip and no longer ahead.
        #expect(legs.next(now: under)?.title == "ICE 100")
        #expect(legs.ahead(now: under).map(\.title) == ["Ferry", "Bus"])
        #expect(legs.nextDeparture(now: under)?.title == "Bus")
        #expect(legs.nextDeparture(now: at("2030-05-03T08:01+02:00")) == nil)
    }
}

@Suite struct NextLegSnapshotTests {
    private let saved = at("2030-04-30T20:00+02:00")
    private func legs() throws -> [TripLeg] {
        try trip(answer(days: [
            [train("a", ["time": "09:40", "end_time": "12:10"])],
            [train("b", ["title": "Island ferry"])],
            [train("c", ["title": "ICE 300", "time": "08:00", "end_time": "09:00"])],
        ])).legs
    }

    @Test func goesOnToTheNextLegWithoutTheApp() throws {
        let now = at("2030-05-01T08:00+02:00")
        let timeline = NextLegSnapshot(try legs(), savedAt: saved, now: now).timeline(now: now)
        func title(_ time: String) -> String? { timeline.last { $0.date <= at(time) }?.leg?.title }
        #expect(timeline.first?.date == now)
        #expect(title("2030-05-01T11:00+02:00") == "ICE 100")
        #expect(title("2030-05-01T12:10+02:00") == "Island ferry")
        #expect(title("2030-05-02T23:59+02:00") == "Island ferry")
        #expect(title("2030-05-03T00:00+02:00") == "ICE 300")
        #expect(title("2030-05-03T09:00+02:00") == nil)
        #expect(timeline.last?.leg == nil)
        let ferry = try #require(timeline.first { $0.leg?.title == "Island ferry" }?.leg)
        #expect(ferry.time.isUnknown)
        #expect(!ferry.isOld(at: at("2030-05-01T20:00+02:00")))
        #expect(timeline.contains { $0.leg?.isOld(at: $0.date) == true && $0.date == saved.addingTimeInterval(TripCopy.oldAfter + 1) })
    }

    @Test func dropsLiveDataThatCanBeWrong() throws {
        let now = at("2030-05-01T09:00+02:00")
        let live = BookedLegLiveStatus(code: "ICE 100", delayMin: 30, cancelled: false, platform: "4", platformChanged: true, zugbindungLifted: false,
                                       expectedArrival: at("2030-05-01T12:40+02:00"))
        let snapshot = NextLegSnapshot(try legs(), savedAt: saved, live: live, now: now)
        #expect(snapshot.leg(at: now)?.live?.platform == "4")
        #expect(snapshot.leg(at: now.addingTimeInterval(1800))?.live == nil)
        // The late train stays until its live arrival.
        #expect(snapshot.leg(at: at("2030-05-01T12:30+02:00"))?.title == "ICE 100")
        #expect(NextLegSnapshot(try legs(), live: .scheduled(try #require(legs()[0].booked)), now: now).leg(at: now)?.live == nil)
    }

    @Test func survivesTheSharedFolder() throws {
        let folder = URL.temporaryDirectory.appending(path: "next-leg-\(UUID())")
        let snapshot = NextLegSnapshot(try legs(), savedAt: saved, now: saved)
        snapshot.save(customDirectory: folder)
        #expect(NextLegSnapshot.load(customDirectory: folder) == snapshot)
        #expect(NextLegSnapshot(TripLeg.merged([], tickets: [ticket()], oldNote: nil), savedAt: saved, now: saved).legs[0].savedAt == nil)
    }
}
