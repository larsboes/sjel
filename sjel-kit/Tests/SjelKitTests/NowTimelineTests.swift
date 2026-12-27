import Foundation
import Testing
@testable import SjelKit

/// Invented days in Berlin.
@Suite("The widgets Now and Needs You")
struct NowTimelineTests {
    private func at(_ time: String, day: String = "2030-01-01") -> Date { TripDate.parse("\(day)T\(time)+01:00")! }
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }
    private func feed(_ time: String, events: [(String, String, String)] = [], decisions: [TodayFeed.Decision] = [], jobs: [TodayFeed.Job] = []) -> TodayFeed {
        TodayFeed(savedAt: at(time), calendar: .init(at: at(time), items: events.map { .init(title: $0.0, start: at($0.1), end: at($0.2)) }, date: "2030-01-01"),
                  tasks: .init(at: at(time), items: []), decisions: .init(at: at(time), items: decisions), jobs: .init(at: at(time), items: jobs),
                  nodes: .init(at: at(time), items: [.init(name: "alpha")]))
    }
    private var train: TodayBoard.Journey {
        .init(trip: "Sample Coast", code: "ICE 100", origin: "Alpha Hbf", destination: "Beta Hbf", departs: at("09:40"), arrives: at("12:10"))
    }
    /// What the widget shows at a time, when iOS never loads it again.
    private func shown(_ moments: [NowMoment], at time: Date) -> NowMoment { moments.last { $0.date <= time }! }

    @Test("The calendars of the device count before the homelab, also without a connection and after midnight")
    func readsTheDeviceFirst() {
        let events = TodayFeed.Event.inOrder([
            .init(title: "Swim", start: at("09:00", day: "2030-01-02"), end: at("10:00", day: "2030-01-02")),
            .init(title: "Dentist", start: at("13:00"), end: at("13:30")), .init(title: "Dentist", start: at("13:00"), end: at("13:30")),
        ])
        #expect(events.map(\.title) == ["Dentist", "Swim"])
        let context = MomentContext(now: at("08:00"), calendar: calendar, place: .away)
        let board = TodayBoard(context: context, events: events, feed: feed("08:00", events: [("Review", "10:00", "11:00")]))
        #expect(board.allEvents.map(\.title) == ["Dentist", "Swim"])
        let offline = TodayBoard(context: context, events: [], feed: nil, problem: .unreachable)
        #expect(offline.eventsTrust == .current && offline.allEvents.isEmpty)
        let moments = NowTimeline.moments(NowInput(knowsTrips: true), events: events, feed: nil, problem: .unreachable, now: at("08:00"), calendar: calendar)
        #expect(shown(moments, at: at("12:30")).title == "Dentist")
        #expect(shown(moments, at: at("07:30", day: "2030-01-02")).title == "Swim")
    }

    @Test("A new calendar shows, birthdays wait for the owner, and the choice is kept")
    func keepsTheChosenCalendars() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sjel-calendars-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var choice = CalendarChoice.load(customDirectory: folder)
        #expect(choice.shows("home", isBirthdays: false) && !choice.shows("birthdays", isBirthdays: true))
        choice.shown = ["home": false, "birthdays": true]
        choice.save(customDirectory: folder)
        let kept = CalendarChoice.load(customDirectory: folder)
        #expect(!kept.shows("home", isBirthdays: false) && kept.shows("birthdays", isBirthdays: true) && kept.shows("work", isBirthdays: false))
    }

    @Test("The widget goes from event to event without a new load")
    func movesOnByItself() {
        let feed = feed("08:00", events: [("Review", "10:00", "11:00"), ("Dentist", "13:00", "13:30")])
        let moments = NowTimeline.moments(NowInput(knowsTrips: true), feed: feed, now: at("08:00"), calendar: calendar)
        #expect(moments.map(\.date) == moments.map(\.date).sorted() && Set(moments.map(\.date)).count == moments.count)
        let morning = shown(moments, at: at("08:01"))
        #expect(morning.title == "Review" && morning.start == at("10:00") && !morning.countsDown && morning.isPrivate)
        #expect(morning.following.map(\.title) == ["Dentist"])
        #expect(shown(moments, at: at("09:00")).countsDown)
        let next = shown(moments, at: at("10:01"))
        #expect(next.title == "Dentist" && next.following.isEmpty)
        #expect(shown(moments, at: at("10:59")).title == "Dentist")
    }

    @Test("A journey counts down, then shows its arrival, then goes")
    func journey() {
        let input = NowInput(journeys: [train], knowsTrips: true)
        let moments = NowTimeline.moments(input, feed: feed("08:00", events: [("Lunch", "13:00", "14:00")]), now: at("08:00"), calendar: calendar)
        let leaving = shown(moments, at: at("09:00"))
        #expect(leaving.title == "Alpha Hbf → Beta Hbf" && leaving.detail == "ICE 100" && leaving.start == at("09:40") && leaving.countsDown)
        #expect(!leaving.isPrivate && leaving.route == .transit && leaving.following.map(\.title) == ["Lunch"])
        let aboard = shown(moments, at: at("10:30"))
        #expect(aboard.title.hasPrefix("Arrives") && aboard.detail == "Beta Hbf · ICE 100" && !aboard.countsDown)
        #expect(shown(moments, at: at("12:11")).title == "Lunch")
    }

    @Test("Old data shows its age, and the next day never shows yesterday's list as today")
    func age() {
        let moments = NowTimeline.moments(NowInput(knowsTrips: true), feed: feed("08:00", events: [("Film", "20:00", "22:00")]), now: at("08:00"), calendar: calendar)
        #expect(shown(moments, at: at("10:59")).savedAt == nil)
        #expect(shown(moments, at: at("11:01")).savedAt == at("08:00"))
        let tomorrow = shown(moments, at: at("06:00", day: "2030-01-02"))
        #expect(tomorrow.isUnknown && tomorrow.title == "Day not loaded" && tomorrow.following.isEmpty)
    }

    @Test("Without an answer nothing reads as free, and the saved trip still leads")
    func offline() {
        let empty = NowTimeline.moments(NowInput(), feed: nil, problem: .unreachable, now: at("08:00"), calendar: calendar)[0]
        #expect(empty.isUnknown && empty.needsProblem == "No connection")
        let trip = NowTimeline.moments(NowInput(journeys: [train], knowsTrips: true), feed: nil, problem: .unreachable, now: at("18:00", day: "2029-12-30"), calendar: calendar)[0]
        #expect(trip.title == "Sample Coast" && trip.kind == "Next trip" && trip.route == .transit)
    }

    @Test("The urgent decision comes first, and last night counts only today")
    func needsAndRest() {
        let feed = feed("08:00", decisions: [.init(id: "a", title: "Update beta"), .init(id: "b", title: "Key leaked", urgent: true)], jobs: [.init(id: "1", title: "backup")])
        let input = NowInput(knowsTrips: true, rest: .init(lastNightHours: 4), restDay: at("00:00"))
        let moments = NowTimeline.moments(input, feed: feed, now: at("08:00"), calendar: calendar)
        #expect(moments[0].needsCount == 3 && moments[0].needs.map(\.title) == ["Key leaked", "backup failed", "Update beta"])
        #expect(moments[0].title == "Key leaked" && moments[0].isPrivate && moments[0].needsProblem == nil)
        let short = NowTimeline.moments(input, feed: nil, now: at("08:00"), calendar: calendar)
        #expect(short[0].kind == "Recovery")
        #expect(shown(short, at: at("08:00", day: "2030-01-02")).kind != "Recovery")
    }

    @Test("Two widgets share one answer, a refusal deletes it, and no connection keeps it")
    func load() async throws {
        let file = URL.temporaryDirectory.appending(path: "now-\(UUID().uuidString)/today.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let answer = try TodayFeed.encoder.encode(feed("08:00", events: [("Review", "10:00", "11:00")]))
        actor Server {
            var asked = 0, status: Int? = 200
            func set(_ value: Int?) { status = value }
            func reply(_ request: URLRequest, _ data: Data) throws -> (Data, URLResponse) {
                asked += 1
                guard let status else { throw URLError(.notConnectedToInternet) }
                return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
        let server = Server()
        let store = SavedAnswer<TodayFeed>(server: URL(string: "https://sjel.example")!, file: file) { try await server.reply($0, answer) }
        #expect(await NowTimeline.load(store: store, input: NowInput(), now: at("08:01"))[0].title == "Review")
        #expect(await NowTimeline.load(store: store, input: NowInput(), now: at("08:02"))[0].title == "Review")
        #expect(await server.asked == 1)
        await server.set(nil)
        #expect(await NowTimeline.load(store: store, input: NowInput(), now: at("09:00"))[0].title == "Review")
        await server.set(403)
        #expect(await NowTimeline.load(store: store, input: NowInput(), now: at("09:30"))[0].isUnknown)
        #expect(await store.saved() == nil)
    }

    @Test("The input survives the App Group file")
    func roundTrip() {
        let folder = URL.temporaryDirectory.appending(path: "now-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = NowInput(journeys: [train], knowsTrips: true, rest: .init(lastNightHours: 7), restDay: at("00:00"))
        input.save(customDirectory: folder)
        #expect(NowInput.load(customDirectory: folder) == input)
    }
}
