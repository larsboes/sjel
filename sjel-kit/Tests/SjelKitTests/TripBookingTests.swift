import Foundation
@testable import SjelKit
import Testing

private let mail = URL(string: "https://mail.google.com/mail/#all/t4")!
private func ferry(_ change: (inout BookingDraft) -> Void = { _ in }) -> BookingDraft {
    var draft = BookingDraft()
    (draft.mode, draft.from, draft.to, draft.day, draft.time) = (.ferry, "Lumen Bay", " Salt Coast ", "2027-02-14", "09:05")
    (draft.endDay, draft.endTime, draft.reference, draft.amount, draft.currency) = ("2027-02-14", "10:40", "SC-7KQ2", "58.00", "EUR")
    change(&draft)
    return draft
}

@Suite struct TripBookingTests {
    /// The web app reads the same file in `service.test.ts`.
    @Test func theOperationIsTheOneOfTheWebApp() throws {
        let file = URL(filePath: #filePath).appending(path: "../../../../web/test/trip-change-v1.json").standardizedFileURL
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: [String: Any]]
        let wanted = (fixture["booking"]!["operations"] as! [[String: Any]])[0]
        let operation = try JSONDecoder().decode(TripOperation.self, from: JSONSerialization.data(withJSONObject: wanted))
        let again = try JSONSerialization.jsonObject(with: JSONEncoder().encode(operation)) as! [String: Any]
        #expect(again as NSDictionary == wanted as NSDictionary)
    }

    @Test func proposesTheTripWhoseDaysHoldTheBooking() async throws {
        let trips = try await SampleBookingServer(SampleBookingServer.trips()).desk().trips()
        #expect(trips.map(\.id) == ["winter", "coast", "lakes"])
        #expect(BookingTrip.proposed(for: ferry(), in: trips)?.id == "coast", "the shorter one of two")
        #expect(BookingTrip.proposed(for: ferry { $0.endDay = "2027-02-25" }, in: trips)?.id == "winter", "it holds the end too")
        #expect(BookingTrip.proposed(for: ferry { $0.day = "2027-07-01" }, in: trips) == nil && BookingTrip.proposed(for: ferry { $0.day = "" }, in: trips) == nil)
    }

    @Test func saysWhatIsMissing() async throws {
        let trips = try await SampleBookingServer(SampleBookingServer.trips()).desk().trips(), trip = try #require(trips.first { $0.id == "coast" })
        #expect(ferry().problem(in: trip) == nil)
        for change: (inout BookingDraft) -> Void in [
            { $0.mode = nil }, { $0.day = "" }, { $0.day = "2027-03-14" }, { $0.endDay = "2027-02-13" }, { $0.amount = "1,234" }, { $0.amount = "about 5" },
            { $0.mode = .hotel }, { ($0.mode, $0.name) = (.hotel, "Pier House") }, { ($0.mode, $0.name, $0.endDay) = (.hotel, "Pier House", "") },
        ] { #expect(ferry(change).problem(in: trip) != nil) }
        #expect(ferry { ($0.mode, $0.name, $0.endDay, $0.amount) = (.hotel, "Pier House", "2027-02-17", "") }.problem(in: trip) == nil)
    }

    @Test func addsALegAndAStay() async throws {
        let server = SampleBookingServer(SampleBookingServer.trips()), desk = server.desk()
        let added = try await desk.add(ferry { $0.clock = "Europe/Berlin" }, mail: mail, from: "Salt Coast Ferry", to: "coast")
        #expect(added.tripTitle == "Salt Coast")
        let item = try #require(server.items("coast").first)
        #expect(item["title"] as? String == "Ferry" && item["location"] as? String == "Lumen Bay" && item["destination"] as? String == "Salt Coast" && item["id"] as? String == added.itemID)
        #expect(item["cost_minor"] as? Int == 5800 && item["state"] as? String == "confirmed" && item["booking"] as? String == "SC-7KQ2")
        // On a device in Lisbon both clocks are the same, so the item names none.
        if TimeZone.current.secondsFromGMT(for: PlanDate.day("2027-02-14")!) != 0 {
            #expect(item["timezone"] as? String == "Europe/Berlin" && item["end_timezone"] as? String == "Europe/Lisbon")
        }
        #expect(server.bodies[0]["summary"] as? String == "Add Ferry: Lumen Bay → Salt Coast" && server.bodies[0]["base_revision"] as? Int == 1)

        let hotel = ferry { ($0.mode, $0.name, $0.address, $0.time, $0.endDay, $0.amount) = (.hotel, "Pier House", "3 Pier Road", "", "2027-02-17", "312,5") }
        _ = try await desk.add(hotel, mail: URL(string: "https://mail.google.com/mail/#all/t5")!, from: "Pier House", to: "coast")
        let stay = try #require(server.items("coast").last)
        #expect(stay["kind"] as? String == "stay" && stay["end_days"] as? Int == 3 && stay["cost_minor"] as? Int == 31250 && stay["destination"] as? String == "" && stay["time"] == nil)
    }

    @Test func theSameMailAddsOneBookingAlsoAfterALostAnswer() async throws {
        let server = SampleBookingServer(SampleBookingServer.trips()), desk = server.desk()
        server.set(.losesAnswer)
        await #expect(throws: BookingFailure.unconfirmed) { try await desk.add(ferry(), mail: mail, from: "Ferry", to: "coast") }
        // The next try finds it, also when it asks for another trip, and it can still be undone.
        let added = try await desk.add(ferry(), mail: mail, from: "Ferry", to: "winter")
        #expect(added.tripID == "coast" && server.items("coast").count == 1 && server.items("winter").isEmpty && server.bodies.count == 1)
        try await desk.undo(added)
        #expect(server.items("coast").isEmpty)
        _ = try await desk.add(ferry(), mail: mail, from: "Ferry", to: "winter")
        #expect(server.items("winter").count == 1)
    }

    @Test func undoGoesBackStepByStepAndNeverTakesAnotherChange() async throws {
        let server = SampleBookingServer(SampleBookingServer.trips()), desk = server.desk(), other = URL(string: "https://mail.google.com/mail/#all/t5")!
        let first = try await desk.add(ferry(), mail: mail, from: "Ferry", to: "coast")
        let second = try await desk.add(ferry { $0.day = "2027-02-18"; $0.endDay = "" }, mail: other, from: "Ferry", to: "coast")
        await #expect(throws: BookingFailure.cannotUndo, "the later one goes first") { try await desk.undo(first) }
        try await desk.undo(second)
        try await desk.undo(first)
        #expect(server.items("coast").isEmpty)
        let last = try await desk.add(ferry(), mail: mail, from: "Ferry", to: "coast")
        server.touch("coast")
        await #expect(throws: BookingFailure.cannotUndo) { try await desk.undo(last) }
        #expect(server.items("coast").count == 1)
    }

    @Test func withoutTheHomelabNothingIsSaved() async throws {
        let server = SampleBookingServer(SampleBookingServer.trips()), desk = server.desk()
        server.set(.down)
        await #expect(throws: BookingFailure.homelab(.unreachable)) { try await desk.add(ferry(), mail: mail, from: "Ferry", to: "coast") }
        // A web app from before has no such address.
        let address = URL(string: "https://sjel.example")!
        let old: RecordStore.Send = { (Data(), HTTPURLResponse(url: $0.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!) }
        #expect(try await BookingDesk(server: address, editor: TripEditor(server: address, folder: .temporaryDirectory, send: old), send: old).trips().isEmpty)
    }
}
