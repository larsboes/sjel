import Foundation
import Testing
@testable import SjelKit

@MainActor @Suite struct PlanTests {
    private let calendar = PlanCaptureTests.calendar
    private let now = PlanCaptureTests.now
    private static func task(_ id: String, _ name: String, _ fields: [String: RecordValue] = [:]) -> SharedRecord { SharedRecord(id: id, name: name, revision: "1", fields: fields) }
    private func at(_ text: String) -> Date { PlanDate.moment(text, calendar)! }

    @Test func theListsPutEachTaskInOnePlace() {
        let records = [
            Self.task("1", "Late", ["due": "2027-01-04"]), Self.task("2", "Working", ["status": "doing"]), Self.task("3", "In a week", ["due": "2027-01-12"]),
            Self.task("4", "Some day"), Self.task("5", "Shelf", ["status": "idea"]), Self.task("6", "Old", ["status": "done", "closed_on": "2026-12-01"]),
            Self.task("7", "New", ["status": "done", "closed_on": "2027-01-05"]), Self.task("8", "Unknown state", ["status": "paused"])
        ]
        let lists = TaskLists(records, now: now, calendar: calendar)
        #expect(lists.now.map(\.title) == ["Late", "Working"])
        #expect(lists.next.map(\.title) == ["In a week"])
        #expect(lists.later.map(\.title) == ["Some day"])
        #expect(lists.ideas.map(\.title) == ["Shelf"])
        #expect(lists.closed.map(\.title) == ["New", "Old"])
        #expect(TaskLists(records, now: now, calendar: calendar, search: "late").now.count == 1)
        #expect(lists.now[0].dueText(now, calendar)?.hasPrefix("Overdue") == true)
    }

    @Test func aTaskKnowsItsNextTimeInTheCalendar() {
        let id = PlanSample.id(1), link = SjelRoute.task(id).url, hour = 3600.0
        let times = DeviceCalendar.plannedTasks([
            (link, now - 5 * hour, now - 4 * hour), (link, now + 30 * hour, now + 31 * hour), (link, now + 2 * hour, now + 3 * hour),
            (SjelRoute.goal(id).url, now + hour, now + 2 * hour), (nil, now + hour, now + 2 * hour), (URL(string: "https://example.com"), now + hour, now + 2 * hour)
        ], now: now)
        #expect(times == [id: now + 2 * hour])
    }

    @Test func aTickWithoutAConnectionShowsAtOnceGoesOutLaterAndCanGoBack() async throws {
        let server = SampleRecordServer(Self.task("1", "Water"))
        let book = RecordBook(.tasks, store: server.store())
        await book.open()
        server.set { $0.line = .down }
        await book.move(PlanTask(book.records[0])!, to: .done)
        #expect(PlanTask(book.records[0])?.state == .done)
        #expect(book.waiting == 1)
        #expect(book.last?.text == "Done: Water")
        server.set { $0.line = .up }
        await book.refresh()
        #expect(server.record("1")?.fields["status"]?.text == "done")
        #expect(book.waiting == 0)
        await book.undo()
        #expect(PlanTask(server.record("1")!)?.state == .open)
    }

    @Test func aCaptureWithoutAConnectionIsKeptAndUndoTakesItBack() async throws {
        let server = SampleRecordServer(Self.task("1", "Water"))
        let book = RecordBook(.tasks, store: server.store())
        await book.open()
        server.set { $0.line = .down }
        #expect(await book.capture(PlanCapture("Call [the] harbour #Trip", now: now, calendar: calendar), as: .idea, calendar: calendar))
        #expect(book.records.contains { $0.name == "Call the harbour" && $0.fields["status"]?.text == "idea" })
        await book.undo()
        #expect(book.records.map(\.name) == ["Water"])
        #expect(book.waiting == 0)
        server.set { $0.line = .up }
        #expect(await book.capture(PlanCapture("Buy a lamp"), as: .task))
        #expect(server.state.withLock { $0.records.count } == 2)
    }

    @Test func aDeletedRecordComesBack() async throws {
        let server = SampleRecordServer(Self.task("1", "Water"), Self.task("2", "Sow"))
        let book = RecordBook(.tasks, store: server.store())
        await book.open()
        #expect(await book.delete(book.record("1")!))
        #expect(book.records.map(\.name) == ["Sow"])
        await book.undo()
        #expect(book.records.count == 2)
    }

    @Test func freeTimeKeepsAPauseAndNeverOffersThePast() {
        let events = [
            TodayFeed.Event(title: "A", start: at("2027-01-06T15:00"), end: at("2027-01-06T16:05")),
            TodayFeed.Event(title: "Overlaps", start: at("2027-01-06T15:30"), end: at("2027-01-06T17:00")),
            TodayFeed.Event(title: "Holiday", start: at("2027-01-06T00:00"), end: at("2027-01-07T00:00"), allDay: true)
        ]
        let gaps = FreeTime().gaps(events, minutes: 30, now: at("2027-01-06T14:07"), days: 2, calendar: calendar)
        #expect(gaps.map { PlanDate.text(moment: $0.start, calendar) } == ["2027-01-06T14:15", "2027-01-06T17:15", "2027-01-07T08:00"])
        #expect(gaps.map { PlanDate.text(time: $0.end, calendar) } == ["14:50", "21:00", "21:00"])
        let offers = FreeTime().offers(events, minutes: 60, now: at("2027-01-06T14:07"), days: 2, calendar: calendar)
        #expect(PlanDate.text(moment: offers[0].start, calendar) == "2027-01-06T17:15")
        #expect(offers.allSatisfy { FreeTime.conflict($0, in: events) == nil })
        #expect(FreeTime.conflict(DateInterval(start: at("2027-01-06T16:30"), duration: 600), in: events)?.title == "Overlaps")
    }

    @Test func theHoursOfTheOwnerDecideWhatIsOpen() throws {
        let body = #"{"schema":1,"saved_at":1,"days":[{"date":"2027-01-06","work":[[540,720],[780,1020]],"free":[[1080,1440]]},{"date":"2027-01-07","work":[],"free":[]}]}"#
        let hours = try PlanHours.read(Data(body.utf8), askedAt: nil)
        let events = [TodayFeed.Event(title: "Choir", start: at("2027-01-06T19:00"), end: at("2027-01-06T20:00"))]
        func open(_ part: PlanHours.Part) -> [String] {
            FreeTime(hours, part: part).gaps(events, minutes: 30, now: at("2027-01-06T10:00"), days: 3, calendar: calendar)
                .map { "\(PlanDate.text(moment: $0.start, calendar)) \(PlanDate.text(time: $0.end, calendar))" }
        }
        #expect(open(.free) == ["2027-01-06T18:00 18:50", "2027-01-06T20:15 00:00", "2027-01-08T08:00 21:00"], "a day after the answer has the usual hours")
        #expect(open(.work) == ["2027-01-06T10:00 12:00", "2027-01-06T13:00 17:00"])
        #expect(WeekReview(tasks: [], calendarEvents: events, hours: hours, now: at("2027-01-06T10:00"), calendar: calendar).free.map(\.minutes).prefix(2) == [275, 0])
    }

    @Test func remindersComeInOnceWithOneWayBack() async throws {
        let reminders = [
            ReminderItem(id: "r1", title: "Milk #2 tomorrow", list: "Shop", notes: "Oat", due: at("2027-01-07T09:00"), hasTime: true, priority: 1),
            ReminderItem(id: "r2", title: "Rent", list: "Home", due: at("2027-02-01T00:00"), repeats: true),
            ReminderItem(id: "r3", title: "Other", list: "Work")
        ]
        let plan = ReminderImport(reminders, lists: ["Shop", "Home"], known: [], calendar: calendar)
        #expect(plan.new.map(\.name) == ["Rent", "Milk 2 tomorrow"])
        #expect(plan.new[0].losses == ["Repeats"])
        #expect(plan.new[1].values == ["project": "Shop", "due": "2027-01-07", "remind_at": "2027-01-07T09:00", "priority": "now"])
        let server = SampleRecordServer(), store = server.store()
        try await store.refresh(.tasks)
        _ = try await store.add(plan)
        #expect(server.state.withLock { $0.records.map(\.text) } == ["", "Oat"])
        let again = ReminderImport(reminders, lists: ["Shop", "Home"], known: try await store.records(.tasks), calendar: calendar)
        #expect(again.new.isEmpty)
    }

    @Test func theWeekKnowsWhatHappenedAndWhatWaits() {
        let review = WeekReview(
            tasks: [Self.task("1", "A", ["status": "done", "closed_on": "2027-01-02"]), Self.task("2", "B", ["status": "done", "closed_on": "2026-12-20"]), Self.task("3", "C", ["due": "2027-01-01"])],
            events: [Self.task("4", "Fair", ["day": "2027-01-20", "verdict": "maybe"]), Self.task("5", "Gig", ["day": "2027-01-20", "verdict": "go"]), Self.task("6", "Past", ["day": "2027-01-01"])],
            now: now, calendar: calendar)
        #expect(review.done.map(\.title) == ["A"])
        #expect(review.late.map(\.title) == ["C"])
        #expect(review.undecided.map(\.title) == ["Fair"])
        #expect(review.free.map(\.minutes) == [7 * 60, 780, 780, 780, 780, 780, 780])
    }

    @Test func anEventThatEndsAfterMidnightEndsOnTheNextDay() {
        let event = PlanEvent(Self.task("1", "Gig", ["day": "2027-01-06", "time": "22:00", "end_time": "01:00", "coordinates": .list([.decimal(50.5), .whole(7)])]), calendar: calendar)
        #expect(event.end == at("2027-01-07T01:00"))
        #expect(event.position?.lat == 50.5)
        #expect(!event.isOver(at("2027-01-07T00:30"), calendar) && event.isOver(at("2027-01-07T02:00"), calendar))
    }
}
