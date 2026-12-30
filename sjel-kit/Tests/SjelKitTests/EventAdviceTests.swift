import Foundation
import Testing
@testable import SjelKit

@MainActor @Suite struct EventAdviceTests {
    private let calendar = PlanCaptureTests.calendar
    private let now = PlanCaptureTests.now
    private let home = SharedRecord(id: "home", name: "Flat", revision: "1", fields: ["kind": "Home", "coordinates": .words(["40.0", "-8.0"])])
    private func at(_ text: String) -> Date { PlanDate.moment(text, calendar)! }
    /// Kilometres to the north of home.
    private func away(_ km: Double) -> RecordValue { .words([String(40 + km / 111.195), "-8.0"]) }
    private func event(_ name: String, _ fields: [String: RecordValue] = [:]) -> PlanEvent { PlanEvent(SharedRecord(id: name, name: name, revision: "1", fields: fields), calendar: calendar) }
    private var gig: [String: RecordValue] { ["day": "2027-01-15", "time": "20:00", "venue": "Pier Hall", "city": "Lumen Bay", "kind": "music", "price": "€20", "coordinates": away(12)] }
    private func facts(_ events: [TodayFeed.Event]? = [], trip: TripPlan? = nil) -> EventFacts { EventFacts(calendar: events, trip: trip, places: [home], now: now, in: calendar) }
    private func trip(_ first: String, _ last: String) -> TripPlan {
        let stop = TripPlan.Stop(name: "Old Port", summary: nil, kind: nil, latitude: 45, longitude: -8)
        return TripPlan(title: "Salt Coast — \(first)", start: PlanDate.day(first, calendar)!, end: PlanDate.day(last, calendar)!, days: [], pinned: [stop], relativePath: "", markdown: "", cover: nil, calendar: calendar)
    }
    private func hint(_ event: PlanEvent, _ judged: [PlanEvent] = [], _ facts: EventFacts) -> EventAdvice { EventJudge([event] + judged, facts: facts, now: now, calendar: calendar).advice(event) }
    private func past(_ name: String, _ verdict: String, _ more: [String: RecordValue] = [:]) -> PlanEvent {
        event(name, ["day": "2026-05-01", "venue": "Pier Hall", "city": "Lumen Bay", "kind": "music", "verdict": .text(verdict)].merging(more) { $1 })
    }

    @Test func aFreeEveningNearHomeWithLikedOnesIsGo() {
        let advice = hint(event("Tide", gig), [past("Salt", "go"), past("Foam", "go")], facts())
        #expect(advice.verdict == .go)
        #expect(advice.text == "Free that evening · About 12 km from home · You said Go to 2 like it")
    }

    @Test func withoutSimilarOnesItSaysSo() {
        let other = event("Glass fair", ["verdict": "go", "venue": "Dock", "kind": "exhibition"])
        let advice = hint(event("Tide", gig), [other], facts())
        #expect(advice.verdict == nil)
        #expect(advice.text == "Free that evening · About 12 km from home · Too little to judge")
        #expect(hint(event("Tide"), [], EventFacts(now: now, in: calendar)).text == "Too little to judge")
        // The same kind once is a coincidence.
        #expect(hint(event("Tide", gig), [event("Foam", ["verdict": "go", "kind": "music"])], facts()).verdict == nil)
    }

    @Test func oneSimilarEventIsNeverEnoughForGo() {
        #expect(hint(event("Tide", gig), [past("Salt", "go")], facts()).verdict == .maybe)
    }

    @Test func goNeedsACalendarAndADay() {
        let liked = [past("Salt", "go"), past("Foam", "go")]
        let unknown = hint(event("Tide", gig), liked, facts(nil))
        #expect(unknown.verdict == .maybe && unknown.text.hasSuffix("Calendar not checked"))
        let far = hint(event("Tide", gig.merging(["day": "2028-01-15"]) { $1 }), liked, facts())
        #expect(far.verdict == .maybe && far.text.hasSuffix("Calendar not checked"))
        let undated = hint(event("Tide", gig.filter { !["day", "time"].contains($0.key) }), liked, facts())
        #expect(undated.verdict == .maybe && undated.text.hasSuffix("No day yet"))
    }

    @Test func aClashIsNotUnlessTheOwnerLikesSuchEvents() {
        let choir = TodayFeed.Event(title: "Choir", start: at("2027-01-15T19:00"), end: at("2027-01-15T20:30"))
        let advice = hint(event("Tide", gig), [], facts([choir]))
        #expect(advice.verdict == .not && advice.reasons.first?.text == "“Choir” is at that time")
        #expect(hint(event("Tide", gig), [past("Salt", "go"), past("Foam", "go")], facts([choir])).verdict == .maybe)
        // It ends before the event, lasts all day or is the event itself.
        let harmless = [TodayFeed.Event(title: "Dinner", start: at("2027-01-15T18:00"), end: at("2027-01-15T20:00")),
                        TodayFeed.Event(title: "Holiday", start: at("2027-01-15T00:00"), end: at("2027-01-16T00:00"), allDay: true),
                        TodayFeed.Event(title: "Concert: Tide", start: at("2027-01-15T20:00"), end: at("2027-01-15T22:00"))]
        #expect(hint(event("Tide", gig), [], facts(harmless)).reasons.first?.text == "Free that evening")
        // Another event with Go counts also without access to the calendar.
        let going = event("Glass fair", ["day": "2027-01-15", "time": "21:00", "verdict": "go"])
        #expect(hint(event("Tide", gig), [going], facts(nil)).verdict == .not)
    }

    @Test func anEventWithoutATimeCountsTheOthersOfTheDay() {
        let whole = event("Tide", gig.filter { $0.key != "time" })
        #expect(hint(whole, [], facts()).reasons.first == .init(text: "Nothing else that day", points: 1))
        let choir = TodayFeed.Event(title: "Choir", start: at("2027-01-15T19:00"), end: at("2027-01-15T20:30"))
        #expect(hint(whole, [], facts([choir])).reasons.first == .init(text: "1 other event that day", points: 0))
    }

    @Test func aTripElsewhereIsAClashAndATripThereIsNot() {
        let away = hint(event("Tide", gig), [], facts(trip: trip("2027-01-13", "2027-01-18")))
        #expect(away.verdict == .not && away.text == "You are away then: Salt Coast")
        let there = hint(event("Tide", gig.merging(["coordinates": .words(["45.1", "-8.0"]), "city": "Port"]) { $1 }), [], facts(trip: trip("2027-01-13", "2027-01-18")))
        #expect(there.verdict == nil && there.reasons.map(\.text) == ["On your trip: Salt Coast", "Free that evening"])
        #expect(hint(event("Tide", gig), [], facts(trip: trip("2027-01-10", "2027-01-15"))).reasons.first?.text == "Travel day: Salt Coast")
        #expect(hint(event("Tide", ["day": "2027-01-15"]), [], facts(trip: trip("2027-01-13", "2027-01-18"))).reasons.first == .init(text: "During your trip: Salt Coast", points: 0))
        #expect(hint(event("Tide", gig), [], facts(trip: trip("2027-01-16", "2027-01-18"))).reasons.first?.text == "Free that evening")
        let week = event("Tide", ["day": "2027-01-15", "end_day": "2027-01-20", "city": "Lumen Bay"])
        #expect(hint(week, [], facts(trip: trip("2027-01-13", "2027-01-18"))).reasons.first?.points == 0)
    }

    @Test func twoOldNotsOutweighAFreeEveningAndKeepTheReason() {
        let advice = hint(event("Tide", gig), [past("Salt", "not", ["reason": "Too loud"]), past("Foam", "not")], facts())
        #expect(advice.verdict == .not)
        #expect(advice.reasons.last?.text == "You said Not to 2 like it: “Too loud”")
        let mixed = hint(event("Tide", gig), [past("Salt", "go"), past("Foam", "not", ["reason": "Too loud"])], facts())
        #expect(mixed.verdict == .maybe && mixed.reasons.last?.text == "You said Go to 1, Not to 1 like it")
        #expect(hint(event("Tide", gig), [past("Salt", "go"), past("Foam", "go"), past("Kelp", "maybe")], facts()).reasons.last?.text == "You said Go to 2 of 3 like it")
    }

    @Test(arguments: ["Too far", "Zu weit weg", "Keine Zeit", "Too expensive for me"]) func aNotForAnotherReasonSaysNothingAboutTheTaste(_ reason: String) {
        let judged = [past("Salt", "not", ["reason": .text(reason)]), past("Foam", "not", ["reason": .text(reason)])]
        #expect(hint(event("Tide", gig), judged, facts()).verdict == nil)
    }

    @Test func aReasonSetsALimitForTheWayAndThePrice() {
        let tooFar = past("Salt", "not", ["reason": "Too far", "coordinates": away(60)])
        let far = event("Tide", gig.merging(["coordinates": away(70)]) { $1 })
        let advice = hint(far, [tooFar], facts())
        #expect(advice.verdict == .not && advice.reasons.last?.text == "About 70 km from home, and 60 km was too far before")
        #expect(hint(event("Tide", gig), [tooFar], facts()).verdict == nil)
        // A Go that was as far ends the limit.
        #expect(!hint(far, [tooFar, event("Lantern", ["verdict": "go", "coordinates": away(90)])], facts()).text.contains("too far"))

        let tooDear = past("Salt", "not", ["reason": "Zu teuer", "price": "45 €"])
        #expect(hint(event("Tide", gig.merging(["price": "€50"]) { $1 }), [tooDear], facts()).reasons.last?.text == "45 € was too much before")
        #expect(hint(event("Tide", gig.merging(["price": "$50"]) { $1 }), [tooDear], facts()).verdict == nil)
    }

    @Test(arguments: [("€24.50", 24.5, "EUR"), ("ab 18 €", 18, "EUR"), ("1.200 EUR", 1200, "EUR"), ("£1,050.50", 1050.5, "GBP"), ("Free", 0, "EUR"), ("12", 12, "EUR")])
    func aPriceIsANumberWithACurrency(_ text: String, _ amount: Double, _ currency: String) {
        #expect(EventJudge.Price(text)?.amount == amount && EventJudge.Price(text)?.currency == currency)
    }
    @Test func anUnclearPriceDoesNotCount() { #expect(EventJudge.Price("¥3500") == nil && EventJudge.Price("Ask at the door") == nil) }

    @Test func theSameWordsMakeEventsSimilarButThePlaceDoesNot() {
        let judged = [event("Lantern concert of light", ["verdict": "go"]), event("Lantern concert in spring", ["verdict": "go"])]
        #expect(hint(event("The great lantern concert", ["day": "2027-01-15", "time": "20:00"]), judged, facts()).verdict == .go)
        #expect(hint(event("Lumen Bay night tour", ["city": "Lumen Bay"]), [event("Lumen Bay by night", ["verdict": "go", "city": "Lumen Bay"])], facts()).verdict == nil)
    }

    @Test func onlyOpenEventsGetAHint() {
        let events = [event("Tide", gig), past("Salt", "go"), past("Foam", "go"), event("Lantern", gig.merging(["verdict": "maybe", "day": "2027-01-16"]) { $1 }),
                      event("Quiet", ["verdict": "maybe", "day": "2027-01-17"]), event("Going", gig.merging(["verdict": "go", "day": "2027-01-18"]) { $1 }), event("Over", ["day": "2027-01-02"])]
        let found = EventAdvice.open(events, facts: facts(), now: now, calendar: calendar)
        #expect(Set(found.keys) == ["Tide", "Lantern"])
    }

    @Test func aReasonKeepsTheFieldsThatTheAppDoesNotKnow() async throws {
        let server = SampleRecordServer(SharedRecord(id: "1", name: "Tide", revision: "1", fields: ["day": "2027-01-15", "future": .group(["a": .whole(1)])]))
        let book = RecordBook(.events, store: server.store())
        await book.open()
        #expect(PlanEvent(book.records[0]).reason.isEmpty && PlanEvent(book.records[0]).kind.isEmpty)
        #expect(await book.save(book.records[0], values: ["verdict": "not"], done: "Not"))
        #expect(await book.save(book.records[0], values: ["reason": "Too loud"], done: "Reason"))
        #expect(server.record("1")?.fields == ["day": "2027-01-15", "future": .group(["a": .whole(1)]), "verdict": "not", "reason": "Too loud"])
    }
}
