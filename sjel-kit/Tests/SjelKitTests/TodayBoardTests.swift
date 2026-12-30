import Foundation
import Testing
@testable import SjelKit

/// Invented days in Berlin.
@Suite("Today board")
struct TodayBoardTests {
    private static let day = "2030-01-01"
    /// A time on the day.
    private func at(_ time: String, day: String = Self.day) -> Date { TripDate.parse("\(day)T\(time)+01:00")! }
    private func event(_ title: String, _ from: String, _ to: String) -> TodayFeed.Event { .init(title: title, start: at(from), end: at(to)) }
    private func context(_ time: String, day: String = Self.day, leg: TodayBoard.Journey? = nil, trip: TodayBoard.Journey? = nil) -> MomentContext {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return MomentContext(now: at(time, day: day), calendar: calendar, place: .away,
                             nextDeparture: leg.map { .init(title: "\($0.origin) → \($0.destination)", start: $0.departs, detail: $0.code) },
                             tripUnderWay: trip.map { .init(title: "\($0.origin) → \($0.destination)", arrives: $0.arrives, detail: $0.code) })
    }
    private func feed(_ time: String, events: [TodayFeed.Event]? = [], tasks: [TodayFeed.Task]? = [], decisions: [TodayFeed.Decision]? = []) -> TodayFeed {
        func source<Item>(_ items: [Item]?) -> TodayFeed.Source<Item> { .init(state: items == nil ? .missing : .ok, at: items == nil ? nil : at(time), items: items) }
        var calendar = source(events)
        calendar.date = Self.day
        return TodayFeed(savedAt: at(time), calendar: calendar, tasks: source(tasks), decisions: source(decisions),
                         nodes: .init(at: at(time), items: [.init(name: "alpha"), .init(name: "beta", state: "off")]))
    }
    private var train: TodayBoard.Journey {
        .init(trip: "Sample Coast", code: "ICE 100", origin: "Alpha Hbf", destination: "Beta Hbf", departs: at("09:40"), arrives: at("12:10"))
    }
    private var ferry: TodayBoard.Journey {
        .init(trip: "Sample Coast", code: "F 7", origin: "Beta Pier", destination: "Gamma", departs: at("14:00"), arrives: at("15:00"))
    }

    @Test("First use without a connection: nothing reads as free or done")
    func firstUseOffline() {
        let board = TodayBoard(context: context("09:00"), feed: nil, problem: .unreachable)
        #expect(board.lead.isUnknown && board.lead.moment == nil)
        #expect(board.lead.title == "Day not loaded" && board.lead.detail == nil)
        #expect(board.notice == .init(text: "Sjel’s web app does not answer. Check Tailscale.", canRetry: true))
        #expect(TodayBoard(context: context("09:00"), feed: nil, problem: .unsupported).tasksTrust == .unknown("Update Sjel"))
        for trust in [board.eventsTrust, board.needsTrust, board.tasksTrust] {
            #expect(trust == .unknown("No connection"))
        }
        #expect(board.homelab == .init(level: .unknown, title: "Unknown", detail: ""))
    }

    @Test("Without the homelab the next journey leads, also when it is days away")
    func offlineWithATrip() {
        for saved in [nil, feed("08:00")] {
            let days = context("18:00", day: "2029-12-28", leg: train)
            let board = TodayBoard(context: days, journeys: [train, ferry], feed: saved, problem: .unreachable)
            #expect(board.lead.journey == train && board.lead.title == "Sample Coast" && board.lead.isUnknown)
            #expect(board.lead.detail == "Alpha Hbf → Beta Hbf · ICE 100")
            #expect(board.journey == ferry, "The journey that leads is not repeated")
            #expect(!board.eventsTrust.isKnown && board.notice?.canRetry == true)
        }
        let fresh = TodayBoard(context: context("18:00"), journeys: [train], feed: feed("17:58"))
        #expect(fresh.lead.title == "Nothing left today" && fresh.lead.journey == nil && fresh.notice == nil)
    }

    @Test("Without the homelab and without a trip, a short night leads before an empty headline")
    func offlineAfterAShortNight() {
        var morning = context("09:00")
        morning.rest = .init(lastNightHours: 5)
        let board = TodayBoard(context: morning, feed: nil, problem: .unreachable)
        #expect(board.lead.moment?.kind == .recovery && board.lead.isUnknown && board.rest == nil)
    }

    @Test("The countdown runs from the given time to the start", arguments: [
        ("09:41", "in 1 h 19 min"), ("10:00", "in 1 h"), ("10:20", "in 40 min"), ("10:59", "in 1 min"), ("11:00", "now"),
    ])
    func countdown(now: String, left: String) {
        let board = TodayBoard(context: context(now), feed: feed(now, events: [event("Dentist", "11:00", "11:30")]))
        #expect(board.lead.title == "Dentist" && board.lead.detail == "\(MomentComposer.clock(at("11:00"), context(now))) · \(left)")
    }

    @Test("A failed run is one need. A pass clears it, and an old copy never reads as a fresh pass")
    func nightly() throws {
        var day = feed("09:00", decisions: [.init(id: "a", title: "Check now", urgent: true)])
        day.nightly = .init(at: at("05:00"), items: ["web", "app"])
        let board = TodayBoard(context: context("09:00"), feed: day)
        #expect(board.needs.map(\.kind) == [.decision, .nightly])
        #expect(board.needsCount == 2 && board.homelab.level == .attention)
        #expect(board.needs.last?.detail.contains("web, app") == true)
        let alone = TodayFeed(savedAt: at("09:00"), nightly: day.nightly)
        let onlyNightly = TodayBoard(context: context("09:00"), feed: alone)
        #expect(onlyNightly.needsTrust == .current && onlyNightly.needsCount == 1)
        let copy = feed("09:00").over(day)
        #expect(copy.nightly?.state == .old && copy.nightly?.items == ["web", "app"])
        day.nightly?.items = []
        #expect(TodayBoard(context: context("09:00"), feed: day.over(copy)).needsCount == 1)
        day.nightly?.at = at("05:00").addingTimeInterval(-37 * 3600)
        #expect(TodayBoard(context: context("09:00"), feed: day).needs.last?.title == "Nightly checks out of date")
    }

    @Test("An empty day with fresh answers is free")
    func emptyDay() {
        let board = TodayBoard(context: context("09:00"), feed: feed("08:58"))
        #expect(board.lead.title == "Nothing left today" && !board.lead.isUnknown)
        #expect(board.lead.detail == "No events, journeys or tasks")
        let part = TodayBoard(context: context("09:00"), knowsTrips: false, feed: feed("08:58", tasks: nil))
        #expect(part.lead.detail == "No events", "Only what is known can be empty")
        #expect(board.needsTrust == .current && board.needs.isEmpty)
        #expect(board.homelab == .init(level: .fine, title: "1 of 2 on", detail: "alpha, beta"))
    }

    @Test("An empty answer from this morning does not promise a free evening")
    func emptyButOld() {
        let board = TodayBoard(context: context("18:00"), feed: feed("08:00"), problem: .unreachable)
        #expect(board.lead.isUnknown)
        #expect(board.needsTrust == .old(at("08:00")) && board.eventsTrust == .old(at("08:00")))
        #expect(board.age == .init(places: [], time: at("08:00")), "Everything is old, so no names")
        #expect(TodayBoard(context: context("08:05"), feed: feed("08:00")).age == nil)
        #expect(board.homelab.level == .unknown)
    }

    @Test("Yesterday's calendar says nothing about today, and a task gets overdue without a new answer")
    func nextDay() {
        let saved = feed("20:00", events: [event("Late show", "23:00", "23:30")], tasks: [.init(title: "Order seeds", project: "Garden", due: Self.day)])
        let board = TodayBoard(context: context("07:00", day: "2030-01-02"), feed: saved, problem: .unreachable)
        #expect(!board.eventsTrust.isKnown && board.events.isEmpty)
        #expect(board.tasks.first?.due == .overdue && board.tasksTrust == .old(at("20:00")))
        #expect(board.lead.moment?.kind == .tasks)
        #expect(board.age?.time == at("20:00"), "An unknown calendar has no age")
    }

    @Test("A full day: the next event leads and is not repeated")
    func fullDay() {
        let day = [TodayFeed.Event(title: "Market day", start: at("00:00"), end: at("00:00", day: "2030-01-02"), allDay: true),
                   event("Breakfast", "08:00", "08:30"), event("Workshop", "09:00", "11:00"), event("Dentist", "14:00", "14:30"), event("Dinner", "19:00", "21:00")]
        let board = TodayBoard(context: context("10:00"), feed: feed("09:58", events: day, tasks: [.init(title: "Order seeds", project: "Garden")],
            decisions: [.init(id: "a", title: "Review alpha"), .init(id: "b", title: "Update beta")]))
        #expect(board.lead.title == "Dentist" && board.lead.detail == "\(MomentComposer.clock(at("14:00"), context("10:00"))) · in 4 h")
        #expect(board.events.map(\.title) == ["Market day", "Workshop", "Dinner"])
        #expect(board.needs.map(\.title) == ["Review alpha", "Update beta"] && board.needsCount == 2)
        #expect(board.nextNeed?.title == "Review alpha" && board.nextTask?.task.title == "Order seeds")
    }

    @Test("An urgent decision leads, and its place shows the next one")
    func urgent() {
        let board = TodayBoard(context: context("10:00"), feed: feed("09:58", decisions: [.init(id: "a", title: "Review alpha"),
            .init(id: "b", title: "Rotate a key", detail: "It leaked", urgent: true)]))
        #expect(board.lead.title == "Rotate a key" && board.lead.detail == "It leaked")
        #expect(board.nextNeed?.title == "Review alpha" && board.needsCount == 2)
    }

    @Test("A travel day: the booked journey replaces its calendar entries")
    func travelDay() {
        let events = [TodayFeed.Event(title: "Sample Coast", start: at("00:00"), end: at("00:00", day: "2030-01-02"), allDay: true),
                      event("Train to Beta", "09:45", "12:10"), event("ICE100", "09:40", "12:10"), event("Call Kim", "09:40", "09:50"), event("Beta walk", "16:00", "17:00")]
        let before = TodayBoard(context: context("09:00", leg: train), journeys: [train, ferry], feed: feed("08:58", events: events))
        #expect(before.lead.title == "Departs in 40 min")
        #expect(before.events.map(\.title) == ["Call Kim", "Beta walk"])
        #expect(before.journey == ferry)
        let onBoard = TodayBoard(context: context("10:00", leg: ferry, trip: train), journeys: [train, ferry], feed: feed("09:58", events: events))
        #expect(onBoard.lead.moment?.kind == .trip && onBoard.journey == ferry && onBoard.currentTrip == nil)
        let last = TodayBoard(context: context("14:20", trip: ferry), journeys: [ferry], feed: feed("14:18", events: events))
        #expect(last.journey == nil && last.currentTrip == "Sample Coast")
    }

    @Test("One missing source leaves the others alone")
    func oneMissing() {
        let board = TodayBoard(context: context("10:00"), feed: feed("09:58", events: nil, decisions: nil))
        #expect(board.eventsTrust == .unknown("No data yet"))
        #expect(board.needsTrust == .unknown("No data yet"))
        #expect(board.tasksTrust == .current)
        var gaps = feed("09:58")
        gaps.decisions.partial = true
        #expect(!TodayBoard(context: context("10:00"), feed: gaps).needsTrust.isKnown)
    }

    @Test("The iPhone's own word about a node comes first, and a lost connection is not a lost node")
    func nodes() {
        let alert = MomentContext.Homelab(nodesNeedingYou: 1, headline: "alpha: Not reachable", critical: true)
        let silent = TodayBoard.Nodes(names: ["alpha"], answered: 0, attention: alert)
        let away = TodayBoard(context: context("10:00"), feed: feed("08:00"), problem: .unreachable, nodes: silent)
        #expect(away.lead.moment?.kind != .homelab && away.homelab.title == "Unknown")
        let down = TodayBoard(context: context("10:00"), feed: feed("09:58"), nodes: silent)
        #expect(down.lead.moment?.kind == .homelab && down.homelab.title == "Needs you")
        let fine = TodayBoard(context: context("10:00"), feed: feed("09:58"), nodes: .init(names: ["alpha", "beta"], answered: 2))
        #expect(fine.homelab == .init(level: .fine, title: "All fine", detail: "2 nodes"))
        // Only the web app answered. It can know the services without the name of the machine.
        #expect(TodayBoard(context: context("10:00"), feed: feed("09:58")).homelab == .init(level: .fine, title: "1 of 2 on", detail: "alpha, beta"))
        let bare = TodayFeed(savedAt: at("09:58"), services: .init(state: .ok, at: at("09:58"), failed: 0, items: []))
        #expect(TodayBoard(context: context("10:00"), feed: bare).homelab == .init(level: .fine, title: "All fine", detail: ""))
    }

    @Test("Without an address the build says so")
    func notSetUp() {
        let board = TodayBoard(context: context("10:00"), feed: nil, hasServer: false)
        #expect(board.homelab.title == "Not set up")
        #expect(board.notice == .init(text: "This build has no homelab address.", canRetry: false))
        #expect(board.tasksTrust == .unknown("Not set up"))
    }
}
