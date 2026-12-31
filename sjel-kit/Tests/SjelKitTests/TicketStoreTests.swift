import Foundation
@testable import SjelKit
import Synchronization
import Testing

/// Answers as the web app does, and remembers the bodies.
private final class Desk: Sendable {
    enum Line { case down, answers(Int, String), saves, losesAnswer }
    private let state: Mutex<(line: Line, bodies: [Data])>
    init(_ line: Line) { state = Mutex((line, [])) }
    func set(_ line: Line) { state.withLock { $0.line = line } }
    var bodies: [[String: Any]] { state.withLock { $0.bodies }.map { try! JSONSerialization.jsonObject(with: $0) as! [String: Any] } }

    @Sendable func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try state.withLock { state in
            if case .down = state.line { throw URLError(.notConnectedToInternet) }
            state.bodies.append(request.httpBody ?? Data())
            func answer(_ status: Int, _ text: String) -> (Data, URLResponse) { (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!) }
            if case .answers(let status, let text) = state.line { return answer(status, text) }
            if case .losesAnswer = state.line {
                state.line = .saves
                throw URLError(.networkConnectionLost)
            }
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any], legs = body["legs"] as! [[String: Any]]
            let saved = legs.map { #"{"id": "\#($0["id"]!)", "item_id": "item-\#($0["title"]!)", "other_times": false}"# }.joined(separator: ",")
            return answer(200, #"{"trip_id": "t1", "title": "Salt Coast", "changed": true, "legs": [\#(saved)]}"#)
        }
    }
}

private func ticket(_ code: String = "ICE 100", daysAhead: Double = 3, choice: Ticket.Choice = .automatic) -> Ticket {
    let departs = Date.now.addingTimeInterval(daysAhead * 86400)
    return Ticket(title: "Beta", choice: choice, pdf: "Tickets/a.pdf", legs: [
        .init(mode: .train, code: code, origin: "Alpha", destination: "Beta", departs: TripDate.string(departs), arrives: TripDate.string(departs.addingTimeInterval(7200)),
              bookingRef: "ABC123", coachSeat: "Coach 5 Seat 61", fareType: "Sparpreis"),
    ])
}

@Suite struct TicketStoreTests {
    private let folder = URL.temporaryDirectory.appending(path: "tickets-\(UUID())")
    private func store(_ desk: Desk) -> TicketStore { TicketStore(server: URL(string: "https://sjel.example")!, folder: folder, send: desk.send) }

    @Test func aTicketWaitsOfflineAndGoesOutOnceTheHomelabAnswers() async throws {
        let desk = Desk(.down), one = ticket(), two = ticket("ICE 200", choice: .new)
        #expect(try await store(desk).add(one) == .waiting)
        #expect(try await store(desk).add(two) == .waiting)

        // A new start of the app reads them again. A lost answer sends the same ticket again.
        let later = store(desk)
        desk.set(.losesAnswer)
        await later.send()
        #expect(try await later.all().map(\.state) == [.waiting, .waiting])
        await later.send()
        #expect(desk.bodies.map { $0["id"] as? String } == [one.id, one.id, two.id])
        #expect(desk.bodies.map { $0["trip"] as? String } == ["auto", "auto", "new"])
        #expect(try await later.all().map(\.state) == [
            .saved(tripID: "t1", title: "Salt Coast", items: [one.legs[0].id: "item-Train ICE 100"], otherTimes: []),
            .saved(tripID: "t1", title: "Salt Coast", items: [two.legs[0].id: "item-Train ICE 200"], otherTimes: []),
        ])
        await later.send()
        #expect(desk.bodies.count == 3)

        // The web app reads the same file in `tickets.test.ts`.
        let file = URL(filePath: #filePath).appending(path: "../../../../web/test/ticket-v1.json").standardizedFileURL
        let fixture = (try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: [String: Any]])["ticket"]!
        let leg = (desk.bodies[0]["legs"] as! [[String: Any]])[0], wanted = (fixture["legs"] as! [[String: Any]])[0]
        #expect(Set(leg.keys) == Set(wanted.keys) && Set(desk.bodies[0].keys) == Set(fixture.keys))
        for key in ["title", "from", "to", "booking", "notes"] { #expect(leg[key] as? String == wanted[key] as? String) }
        #expect(desk.bodies[0]["file"] as? String == "Tickets/a.pdf")
    }

    @Test func onlyARefusalEndsTheWait() async throws {
        for status in [403, 404, 405, 500, 503] {
            let desk = Desk(.answers(status, "{}")), store = TicketStore(server: URL(string: "https://sjel.example")!, folder: folder.appending(path: "\(status)"), send: desk.send)
            #expect(try await store.add(ticket()) == .waiting, "\(status)")
        }
        let desk = Desk(.answers(422, #"{"error": "This journey is already in another trip."}"#)), store = store(desk), one = ticket(choice: .trip("t9"))
        #expect(try await store.add(one) == .refused("This journey is already in another trip."))
        desk.set(.saves)
        await store.send()
        #expect(desk.bodies.count == 1, "A refused ticket waits for the owner")
        try await store.retry(one.id)
        #expect(desk.bodies.last?["trip"] as? String == "auto")
        #expect(try await store.all().first?.isSaved == true)
        try await store.discard(one.id)
        #expect(try await store.all().count == 1, "A saved ticket is not discarded")
    }

    @Test func aSavedTicketGoesAfterItsJourneyAndAWaitingOneStays() async throws {
        let desk = Desk(.saves), store = store(desk)
        _ = try await store.add(ticket(daysAhead: -4))
        desk.set(.down)
        _ = try await store.add(ticket("ICE 200", daysAhead: -4))
        await store.send()
        #expect(try await store.all().map { $0.legs[0].code } == ["ICE 200"])
    }

    @Test func anUnreadableFileStays() async throws {
        let file = folder.appending(path: "tickets.json"), text = Data(#"{"format": 2, "tickets": []}"#.utf8)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try text.write(to: file)
        await #expect(throws: TicketStore.Unreadable.self) { _ = try await store(Desk(.saves)).add(ticket()) }
        #expect(try Data(contentsOf: file) == text)
    }

    @Test @MainActor func aWaitingTicketShowsAndASavedOneOnlyAddsItsPDF() async throws {
        let server = SampleTripServer(.answers(status: 200, SampleTripServer.trip())), tickets = server.tickets(folder: folder)
        let trips = TripModel(store: server.store(), tickets: tickets)
        await trips.load { _ in .init() }
        await trips.refresh()
        let train = try #require(trips.trip?.legs.first { $0.code == "IC 520" }?.booked)
        #expect(train.ticketPDFRelativePath == nil)
        let same = Ticket(title: "Same", pdf: "Tickets/b.pdf", legs: [.init(mode: .train, code: "IC 520", origin: "Salt Coast", destination: "Three Lakes", departs: TripDate.string(train.departs),
                                                                             arrives: TripDate.string(train.arrives), coachSeat: "Seat 7")])
        let count = trips.legs.count
        server.set(.down)
        _ = try await tickets.add(ticket())
        _ = try await tickets.add(same)
        await trips.refresh()
        #expect(trips.legs.count == count + 1)
        #expect(trips.legs.last?.booked?.id.hasPrefix("ticket/") == true)
        #expect(trips.legs.first { $0.code == "IC 520" }?.booked?.ticketPDFRelativePath == "Tickets/b.pdf")

        server.set(.answers(status: 200, SampleTripServer.trip()))
        await trips.refresh()
        #expect(trips.tickets.map(\.isSaved) == [true, true])
        #expect(trips.legs.count == count, "The homelab says which legs its trip has")
        #expect(trips.trip?.legs.first { $0.code == "IC 520" }?.booked?.coachSeat == "Seat 7")
    }

    @Test func theTripsNearTheTicketAreOffered() async throws {
        // Coast 12 to 20 February, lakes 1 to 9 May, winter 1 February to 15 March.
        let trips = try await SampleBookingServer(SampleBookingServer.trips()).desk().trips()
        #expect(TicketDays.fitting("2027-02-14", "2027-02-14", in: trips)?.id == "coast")
        #expect(TicketDays.fitting("2027-02-14", "2027-02-21", in: trips)?.id == "winter")
        #expect(TicketDays.fitting("2027-06-14", "2027-06-14", in: trips) == nil)
        #expect(TicketDays.nearby("2027-05-10", "2027-05-10", in: trips).map(\.id) == ["lakes"])
        #expect(TicketDays.nearby("2027-02-22", "2027-02-22", in: trips).map(\.id) == ["winter", "coast"])
        #expect(TicketDays.nearby("2027-07-01", "2027-07-01", in: trips).isEmpty)
    }

    @Test func aClockWithoutACityShowsItsDistance() {
        #expect(TripTime.name(TimeZone(identifier: "Etc/GMT-9")!, at: .now) == "GMT+9")
        #expect(TripTime.name(TimeZone(identifier: "America/New_York")!, at: .now) == "New York")
    }

    @Test func anArrivalFindsItsItem() async throws {
        let desk = Desk(.down), store = store(desk), one = ticket(), leg = one.booked[0]
        _ = try await store.add(one)
        #expect(try await store.all().item(of: leg.id, tripID: nil) == nil)
        desk.set(.saves)
        await store.send()
        let found = try #require(try await store.all().item(of: leg.id, tripID: nil))
        #expect(found == ("t1", "item-Train ICE 100"))
        #expect([Ticket]().item(of: "t2/a", tripID: "t2")! == ("t2", "a"))
        #expect([Ticket]().item(of: "Notes.md", tripID: nil) == nil)
    }
}
