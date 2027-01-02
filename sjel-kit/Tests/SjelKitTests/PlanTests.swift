import Foundation
import Testing
@testable import SjelKit

@MainActor @Suite struct PlanTests {
    private let calendar = PlanCaptureTests.calendar
    private let now = PlanCaptureTests.now
    private static func task(_ id: String, _ name: String, _ fields: [String: RecordValue] = [:]) -> SharedRecord { SharedRecord(id: id, name: name, revision: "1", fields: fields) }
    private func at(_ text: String) -> Date { PlanDate.moment(text, calendar)! }

    @Test func taskDetailsNeedASyncedRecord() async throws {
        let record = Self.task("1", "Water")
        let task = try #require(PlanTask(record))
        let server = SampleRecordServer(record), book = RecordBook(.tasks, store: server.store())
        let page = TasksPage(book, server: URL(string: "https://sjel.example"), hour: 9, note: { _ in })
        await book.open()
        #expect(!TasksPage(book, hour: 9, note: { _ in }).canShowDetails(task))
        #expect(page.canShowDetails(task))
        server.set { $0.line = .down }
        await book.refresh()
        #expect(!page.canShowDetails(task))
        await book.save(record, values: ["priority": "soon"], done: "Saved")
        #expect(book.waiting == 1)
        #expect(!page.canShowDetails(task))
        server.set { $0.line = .up }
        await book.refresh()
        #expect(page.canShowDetails(task))
    }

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

    @Test func laterStandsByProjectAndOnlyTasksWithoutADayWait() {
        let lists = TaskLists([
            Self.task("1", "Lens"), Self.task("2", "Roof", ["project": "home"]), Self.task("3", "Bench", ["project": "Garden"]),
            Self.task("4", "Seeds", ["project": "Garden", "due": "2027-03-01"])
        ], now: now, calendar: calendar)
        #expect(lists.laterByProject.map(\.project) == ["Garden", "home", ""])
        #expect(Set(lists.laterByProject[0].tasks.map(\.title)) == ["Bench", "Seeds"])
        #expect(Set(lists.unsorted.map(\.title)) == ["Lens", "Roof", "Bench"])
    }

    @Test func theMessageNamesTheNextDayOfARepeatingTask() {
        func text(_ records: [SharedRecord], _ ids: [String]) -> String { PlanTask.nextText(after: ids, known: ["1", "2", "3"], in: records, now: now, calendar: calendar) }
        let tomorrow = PlanDate.text(day: calendar.date(byAdding: .day, value: 1, to: now)!, calendar)
        let done = Self.task("1", "Water", ["status": "done", "repeat": "daily"]), next = Self.task("9", "Water", ["repeat": "daily", "due": .text(tomorrow)])
        #expect(PlanTask(next)?.repeats == "Every day")
        #expect(text([done, next], ["1"]) == ". Next: Tomorrow")
        // Another device can add a task in the same moment, and a task can have the same name.
        #expect(text([done, Self.task("9", "Water")], ["1"]).isEmpty && text([Self.task("1", "Water", ["status": "done"]), next], ["1"]).isEmpty)
        #expect(text([done, next, Self.task("2", "Sweep", ["status": "done", "repeat": "weekly"]), Self.task("8", "Sweep", ["repeat": "weekly", "due": "2027-03-01"])], ["1", "2"]) == ". 2 of them come again")
    }

    @Test func aTaskAlertsAtItsPlaceFromItsDayOn() {
        let pier = SharedRecord(id: "pier", name: "Salt Pier", revision: "1", fields: ["coordinates": .words(["36.7", "-4.4"])])
        let nowhere = SharedRecord(id: "nowhere", name: "Nowhere", revision: "1")
        let today = PlanDate.text(day: now, calendar), later = PlanDate.text(day: calendar.date(byAdding: .day, value: 2, to: now)!, calendar)
        let at: [String: RecordValue] = ["remind_place": "pier"]
        func plan(_ tasks: [SharedRecord], limit: Int = 15) -> [TaskPlaceAlert] { TaskPlaceAlert.plan(tasks, places: [pier, nowhere], now: now, limit: limit, calendar: calendar) }
        let tasks = [
            Self.task("1", "Buy rope", at.merging(["project": "Boat"]) { $1 }), Self.task("2", "Today", at.merging(["due": .text(today)]) { $1 }),
            Self.task("3", "Not yet", at.merging(["due": .text(later)]) { $1 }), Self.task("4", "Finished", at.merging(["status": "done"]) { $1 }),
            Self.task("5", "An idea", at.merging(["status": "idea"]) { $1 }), Self.task("6", "No position", ["remind_place": "nowhere"]), Self.task("7", "Deleted place", ["remind_place": "gone"])
        ]
        let found = plan(tasks)
        #expect(Set(found.map(\.id)) == ["1", "2"])
        #expect(found.first { $0.id == "1" }?.detail == "At Salt Pier · Boat")
        #expect(found[0].place.latitude == 36.7 && found[0].place.longitude == -4.4)
        #expect(plan(tasks, limit: 1).count == 1)
    }

    /// The same table as `moves.test.ts` of the web app.
    @Test(arguments: [[:], ["status": "doing"], ["priority": "now", "due": "2027-01-01"], ["status": "idea"], ["due": "2027-01-08", "remind_at": "2027-01-08T09:00"]] as [[String: RecordValue]])
    func eachMoveReachesItsList(_ fields: [String: RecordValue]) async throws {
        for (move, list) in [(PlanMove.now, \TaskLists.now), (.next, \.next), (.later, \.later), (.done, \.closed), (.idea, \.ideas), (.cancel, \.closed)] as [(PlanMove, KeyPath<TaskLists, [PlanTask]>)] {
            // An idea has no list of the open tasks until it is a task.
            if fields["status"] == "idea", PlanMove.lists.contains(move) { continue }
            let server = SampleRecordServer(Self.task("1", "Water", fields)), book = RecordBook(.tasks, store: server.store())
            await book.open()
            let task = PlanTask(book.records[0])!
            #expect(await book.move([task], move, now: now, calendar: calendar) != nil)
            #expect(TaskLists(book.records, now: now, calendar: calendar)[keyPath: list].count == 1, "\(move) of \(fields)")
        }
        let task = PlanTask(Self.task("1", "Water", fields))!
        #expect(PlanMove.week.change(task, now: now, calendar: calendar).values["due"] == .text(PlanDate.text(day: calendar.date(byAdding: .day, value: 7, to: now)!, calendar)))
    }

    @Test func severalTasksMoveTogetherWithOneUndoAlsoWithoutAConnection() async throws {
        for line in [SampleRecordServer.Line.up, .down] {
            let server = SampleRecordServer(Self.task("1", "Water", ["project": "Home"]), Self.task("2", "Sow", ["priority": "soon"]), Self.task("3", "Rake"))
            let book = RecordBook(.tasks, store: server.store())
            await book.open()
            server.set { $0.line = line }
            let tasks = book.records.compactMap { PlanTask($0) }.filter { $0.id != "3" }
            await book.move(tasks, .now)
            #expect(book.last?.text == "Now: 2 tasks")
            #expect(book.records.filter { $0.fields["priority"] == "now" }.count == 2)
            await book.undo()
            #expect(book.record("1")?.fields["priority"]?.text?.nonEmpty == nil)
            #expect(book.record("2")?.fields["priority"] == "soon")
            await book.assign(tasks, to: "Garden")
            #expect(book.records.filter { $0.fields["project"] == "Garden" }.map(\.id).sorted() == ["1", "2"])
        }
    }

    @Test func aTaskThatChangedMeanwhileKeepsAllOfThemAsTheyWere() async throws {
        let server = SampleRecordServer(Self.task("1", "Water"), Self.task("2", "Sow"))
        let book = RecordBook(.tasks, store: server.store())
        await book.open()
        let tasks = book.records.compactMap { PlanTask($0) }
        server.change("2", ["status": "doing"])
        #expect(await book.move(tasks, .done) == nil)
        #expect(book.problem != nil)
        #expect(server.record("1")?.fields["status"] == nil)
    }

    @Test func theSortingGoesOnAndBack() async throws {
        let server = SampleRecordServer(Self.task("1", "Water"), Self.task("2", "Sow"), Self.task("3", "Rake")), book = RecordBook(.tasks, store: server.store())
        let defaults = UserDefaults(suiteName: "sort-\(UUID().uuidString)")!
        await book.open()
        let tasks = ["1", "2", "3"].map { PlanTask(book.record($0)!)! }
        let sort = TaskSort(book, tasks: tasks, defaults: defaults)
        #expect(sort.task?.id == "1" && sort.last == nil)
        sort.answer(.next)
        sort.answer(.later)
        #expect(sort.task?.id == "3" && sort.left == 1)
        await sort.undo()
        #expect(sort.task?.id == "2")
        await sort.undo()
        #expect(sort.task?.id == "1" && sort.last == nil)
        #expect(server.record("1")?.fields["priority"]?.text?.nonEmpty == nil)
        sort.answer(.later)
        // What stays under Later does not come again on this device. With nothing left, all of them do.
        #expect(TaskSort(book, tasks: tasks, defaults: defaults).task?.id == "2")
        #expect(TaskSort(book, tasks: [tasks[0]], defaults: defaults).task?.id == "1")
    }

    @Test func anAnswerThatWasNotSavedComesAgain() async throws {
        let server = SampleRecordServer(Self.task("1", "Water"), Self.task("2", "Sow")), book = RecordBook(.tasks, store: server.store())
        await book.open()
        let sort = TaskSort(book, tasks: ["1", "2"].map { PlanTask(book.record($0)!)! }, defaults: UserDefaults(suiteName: "sort-\(UUID().uuidString)")!)
        server.change("1", ["status": "doing"])
        sort.answer(.done)
        for _ in 0..<200 where sort.left != 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(sort.task?.id == "2" && sort.left == 2 && sort.last == nil)
        sort.answer(.later)
        sort.answer(.done)
        for _ in 0..<200 where server.record("1")?.fields["status"] != "done" { try await Task.sleep(for: .milliseconds(5)) }
        #expect(server.record("1")?.fields["status"] == "done")
    }

    @Test(arguments: [true, false]) func undoKeepsWhatAnotherDeviceDecidedSince(offline: Bool) async throws {
        let server = SampleRecordServer(Self.task("1", "Water"), Self.task("2", "Sow")), book = RecordBook(.tasks, store: server.store())
        await book.open()
        if offline { server.set { $0.line = .down } }
        let both = book.records.map { RecordChange($0, values: ["status": "done"]) }
        let done = try #require(await book.save(both, done: "Done"))
        server.set { $0.line = .up }
        server.change("1", ["status": "cancelled"])
        if offline {
            await book.refresh()
            await book.dismissRefused(try #require(book.refused.first).id)
        }
        #expect(server.record("2")?.fields["status"] == "done")
        #expect(await book.undo(done))
        #expect(book.problem == "1 record changed again since and kept the newer values.")
        #expect(server.record("1")?.fields["status"] == "cancelled")
        #expect(server.record("2")?.fields["status"] == nil)
        #expect(book.record("1")?.fields["status"] == "cancelled")
    }

    @Test func aWaitingChangeGoesBackBeforeItWasSent() async throws {
        let server = SampleRecordServer(Self.task("1", "Water")), book = RecordBook(.tasks, store: server.store())
        await book.open()
        server.set { $0.line = .down }
        let done = try #require(await book.save([RecordChange(book.records[0], values: ["status": "done"])], done: "Done"))
        #expect(await book.undo(done))
        #expect(book.record("1")?.fields["status"] == nil && book.problem == nil)
        server.set { $0.line = .up }
        await book.refresh()
        #expect(server.record("1")?.fields["status"] == nil && book.refused.isEmpty)
    }

    @Test func theHintOfTheWebAppStaysWithoutAConnection() async throws {
        let server = SampleRecordServer(Self.task("1", "Water"))
        server.set { $0.similar = ["1": ["2"]] }
        let store = server.store(), book = RecordBook(.tasks, store: store)
        await book.open()
        #expect(book.similar == ["1": ["2"]])
        server.set { $0.line = .down }
        let later = RecordBook(.tasks, store: store)
        await later.open()
        #expect(later.similar == ["1": ["2"]])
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

    @Test func spokenKindsApplyToUnprefixedTextOffline() async throws {
        let server = SampleRecordServer(), store = server.store()
        try await store.refresh(.tasks)
        server.set { $0.line = .down }
        var notes: [String] = []
        for kind in PlanCapture.Kind.allCases {
            _ = try await PlanBooks.capture("Plant \(kind.rawValue)", kind: kind, store: store) { notes.append($0) }
        }
        #expect(notes == ["Plant note"])
        server.set { $0.line = .up }
        try await store.refresh(.tasks)
        let tasks = try await store.records(.tasks).compactMap { PlanTask($0) }
        #expect(tasks.count == 2)
        #expect(tasks.first { $0.title == "Plant idea" }?.state == .idea)
        #expect(tasks.first { $0.title == "Plant task" }?.state == .open)
    }

    @Test func aCaptureGoesIntoTheProjectOnTheScreenUnlessItNamesOne() async throws {
        let server = SampleRecordServer(), book = RecordBook(.tasks, store: server.store())
        await book.open()
        for text in ["Oil the bench", "Book the ferry #Trip"] { await #expect(book.capture(PlanCapture(text), as: .task, in: "Home")) }
        #expect(book.records.compactMap { PlanTask($0)?.project }.sorted() == ["Home", "Trip"])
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

    @Test func aHiddenDestinationStillBlocksANewConflict() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "calendar-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let choice = CalendarChoice(shown: ["plan": false, "other": false])
        choice.save(customDirectory: folder)
        let slot = try #require(FreeTime().offers([], minutes: 30, now: now, calendar: calendar).first)
        let busy = TodayFeed.Event(title: "Delivery", start: slot.start, end: slot.end, allDay: false)
        let planning = CalendarChoice.load(customDirectory: folder, including: "plan")
        let events = planning.shows("plan", isBirthdays: false) ? [busy] : []
        #expect(FreeTime.conflict(slot, in: events) == busy)
        #expect(!FreeTime().offers(events, minutes: 30, now: now, calendar: calendar).contains(slot))
        #expect(!planning.shows("other", isBirthdays: false))
        #expect(CalendarChoice.load(customDirectory: folder) == choice)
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
