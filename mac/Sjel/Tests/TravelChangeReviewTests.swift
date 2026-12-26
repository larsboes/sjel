import Foundation
import Testing
@testable import Sjel

enum TravelChangeReviewTests {
    static let table = """
    | Flight | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |
    |---|---|---|---|---|---|
    | ZZ 101 | Hamburg | Dublin | 2027-01-16T09:15+01:00 | 2027-01-16T09:35+00:00 | |
    | ZZ 202 | Dublin | Hamburg | 2027-01-19T17:25+00:00 | 2027-01-19T19:45+01:00 | ZZ 303 |
    """

    static let trainTable = """
    ## Confirmed Trains

    | Train | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |
    | --- | --- | --- | --- | --- | --- |
    | ICE 572 | Köln Hbf | München Hbf | 2026-12-10T08:12:00+01:00 | 2026-12-10T12:34:00+01:00 | |
    | RE 10512 | München Hbf | Rosenheim | 2026-12-10T13:00+01:00 | 2026-12-10T13:42+01:00 | S 6 |
    """

    @Test static func main() {
        let iso = ISO8601DateFormatter()
        func at(_ text: String) -> Date { iso.date(from: text)! }
        let range = at("2026-11-23T00:00:00Z")..<at("2027-02-20T00:00:00Z")
        func event(_ title: String, _ start: String, _ end: String) -> ReviewEvent {
            let start = at(start)
            return ReviewEvent(id: .init(calendarID: "cal", itemID: title, occurrence: start),
                               title: title, start: start, end: at(end), allDay: false, isPersonalOneOff: true)
        }
        let outbound = event("Outbound (ZZ101)", "2027-01-16T08:15:00Z", "2027-01-16T09:35:00Z")
        let inbound = event("Return (ZZ 202)", "2027-01-19T17:25:00Z", "2027-01-19T18:45:00Z")
        let obsolete = event("Return (ZZ 303)", "2027-01-19T06:20:00Z", "2027-01-19T07:40:00Z")
        let wrongTime = event("Return (ZZ 202)", "2027-01-19T17:26:00Z", "2027-01-19T18:45:00Z")
        let otherDate = event("Different trip (ZZ 303)", "2027-01-20T06:20:00Z", "2027-01-20T07:40:00Z")
        let otherFlight = event("Not ZZ202 (ZZ 2020)", "2027-01-19T17:25:00Z", "2027-01-19T18:45:00Z")
        let cleanOtherFlight = event("Other (ZZ 2020)", "2027-01-19T17:25:00Z", "2027-01-19T18:45:00Z")
        func statuses(_ events: [ReviewEvent], markdown: String = table) -> [TravelChangeReview.Status] {
            TravelChangeReview.compare(markdown: markdown, source: "Trips/Dublin/Dublin.md",
                                       calendarEvents: events, range: range).map(\.status)
        }
        #expect(statuses([outbound, inbound, obsolete]) == [.present, .present, .superseded])
        #expect(statuses([outbound, inbound, otherDate]) == [.present, .present])
        #expect(statuses([outbound, cleanOtherFlight]) == [.present, .missing])
        #expect(statuses([outbound, wrongTime, obsolete]) == [.present, .review, .superseded])
        #expect(statuses([outbound, inbound, otherFlight]) == [.present, .review])
        #expect(statuses([], markdown: table.replacingOccurrences(of: "17:25+00:00", with: "17:25")) == [.review])
        #expect(statuses([], markdown: table.replacingOccurrences(of: "2027-01-19T17:25", with: "2027-01-32T17:25")) == [.review])
        #expect(statuses([], markdown: table.replacingOccurrences(of: "| ZZ 303 |", with: "| ZZ 202 |")) == [.review])
        #expect(statuses([], markdown: "No explicit flight table").isEmpty)
        let links = TravelChangeReview.compare(markdown: table, source: "Trips/Dublin/Dublin.md",
                                               calendarEvents: [outbound, obsolete], range: range)
        #expect(links[0].googleCalendarURL == nil)
        let lookups = links.compactMap { $0.googleCalendarURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) } }
        #expect(lookups.count == 2)
        #expect(lookups.allSatisfy {
            $0.scheme == "https" && $0.host == "calendar.google.com" && $0.path == "/calendar/u/0/r/search"
        })
        #expect(lookups.map(\.queryItems) == [
            [URLQueryItem(name: "q", value: "ZZ 202")],
            [URLQueryItem(name: "q", value: "ZZ 303")]
        ])
        let malformed = TravelChangeReview.Row(id: "local-only", title: "local-only", status: .review,
                                              detail: "local-only", flightToCheck: "not a flight number")
        #expect(malformed.googleCalendarURL == nil)

        // Confirmed Train tables (3-letter ICE, 5-digit RE, 1-letter S, seconds in ISO 8601, Replaces)
        let icePresent = event("ICE572 Köln → München", "2026-12-10T07:12:00Z", "2026-12-10T11:34:00Z")
        let regionalPresent = event("RE 10512 München → Rosenheim", "2026-12-10T12:00:00Z", "2026-12-10T12:42:00Z")
        let staleSBahn = event("S6 replacement check", "2026-12-10T12:05:00Z", "2026-12-10T12:40:00Z")
        let otherSBahn = event("S 60 unrelated line", "2026-12-10T12:05:00Z", "2026-12-10T12:40:00Z")
        let wrongIceTime = event("ICE 572 Köln → München", "2026-12-10T07:15:00Z", "2026-12-10T11:34:00Z")
        let otherIce = event("ICE 5720 Köln → München", "2026-12-10T07:12:00Z", "2026-12-10T11:34:00Z")

        #expect(statuses([icePresent, regionalPresent, staleSBahn], markdown: trainTable) == [.present, .present, .superseded])
        #expect(statuses([icePresent, regionalPresent, otherSBahn], markdown: trainTable) == [.present, .present])
        #expect(statuses([otherIce, regionalPresent], markdown: trainTable) == [.missing, .present])
        #expect(statuses([wrongIceTime, regionalPresent], markdown: trainTable) == [.review, .present])
        #expect(statuses([], markdown: trainTable.replacingOccurrences(of: "| S 6 |", with: "| RE 10512 |")) == [.review])
        #expect(statuses([], markdown: trainTable.replacingOccurrences(of: "| ICE 572 |", with: "| Train 572 |")) == [.review])

        let trainRows = TravelChangeReview.compare(markdown: trainTable, source: "Trips/Munich/Munich.md",
                                                   calendarEvents: [icePresent, staleSBahn], range: range)
        #expect(trainRows.map(\.mode) == [.train, .train, .train])
        #expect(trainRows[0].status == .present && trainRows[0].googleCalendarURL == nil)
        #expect(trainRows[0].detail == "Train number and both times match.")
        #expect(trainRows[1].status == .missing)
        #expect(trainRows[1].detail.contains("train-number"))
        #expect(trainRows[2].status == .superseded)
        let trainLookups = trainRows.compactMap { $0.googleCalendarURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) } }
        #expect(trainLookups.map(\.queryItems) == [
            [URLQueryItem(name: "q", value: "RE 10512")],
            [URLQueryItem(name: "q", value: "S 6")]
        ])

        // Combined trip note with both Flight and Train tables
        let combined = table + "\n\n" + trainTable
        let combinedRows = TravelChangeReview.compare(markdown: combined, source: "Trips/Combined.md",
                                                      calendarEvents: [outbound, inbound, icePresent, regionalPresent],
                                                      range: range)
        #expect(combinedRows.map(\.mode) == [.flight, .flight, .train, .train])
        #expect(combinedRows.map(\.status) == [.present, .present, .present, .present])

        let malformedTrain = TravelChangeReview.Row(id: "local-train", mode: .train, title: "local-train", status: .review,
                                                    detail: "local-train", flightToCheck: "not a train")
        #expect(malformedTrain.googleCalendarURL == nil)

        print("Passed flight and train review tests: cross-zone times, seconds/UTC, missing legs, duplicates, explicit replacements, and safe Google search links.")
    }
}
