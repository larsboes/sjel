#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import SjelKit

/// Draws the plan pages with invented records. `SJEL_PICTURES=<folder>` saves the pictures, to look at a change without an app.
@MainActor @Suite struct PlanPagePictures {
    static func records(_ now: Date = .now) -> [SharedRecord] {
        func day(_ offset: Int) -> RecordValue { .text(PlanDate.text(day: now.addingTimeInterval(Double(offset) * 86_400))) }
        func task(_ name: String, _ fields: [String: RecordValue]) -> SharedRecord { SharedRecord(id: name, name: name, revision: "1", fields: fields) }
        return [
            task("Water the olive tree", ["due": day(-2), "minutes": 10, "project": "Home"]),
            task("Write the opening scene", ["status": "doing", "minutes": 90, "project": "Salt Coast film"]),
            SharedRecord(id: "call", name: "Call the harbour office", revision: "1", fields: ["due": day(0), "remind_at": .text("\(PlanDate.text(day: now.addingTimeInterval(86_400)))T09:00")], text: "- [ ] Ask about the tide"),
            task("Book the ferry", ["due": day(3), "project": "Trip"]), task("Sort the tide photos", ["priority": "soon"]),
            task("Oil the bench", ["project": "Home", "minutes": 30, "summary": "The dry side first, then the legs."]), task("Oil the garden bench", ["project": "Garden"]), task("Read about lenses", [:]),
            task("Paint the door", ["project": "Home"]), task("Order the seeds", ["project": "Garden", "due": day(40)]),
            task("A map of every lighthouse", ["status": "idea"]), task("Film the storm from the pier", ["status": "idea", "project": "Salt Coast film"]),
            task("Return the lamp", ["status": "done", "closed_on": day(-1)])
        ]
    }

    @Test(arguments: [ColorScheme.light, .dark]) func reading(_ scheme: ColorScheme) async throws {
        try await picture("reading", scheme, size: CGSize(width: 560, height: 360)) {
            SharedItemSheet(text: "", link: URL(string: "https://github.com/example/format"), hour: 10, save: { _, _ in .saved }, close: {})
        }
        let queue = SharedItemQueue(folder: .temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: queue.folder) }
        let store = RecordStore(server: URL(string: "https://sjel.example")!, folder: queue.folder) { request in
            (Data(#"{"error":"Choose a different title."}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 422, httpVersion: nil, headerFields: nil)!)
        }
        try queue.keep(SharedItem(kind: .reading, text: "A faster formatter", link: URL(string: "https://github.com/example/format")))
        _ = await queue.sendAll(to: store)
        try await picture("reading-refused", scheme, size: CGSize(width: 400, height: 180)) {
            ReadingRefusals(queue: queue, store: store).frame(maxWidth: .infinity, maxHeight: .infinity).background(SjelSurface.canvas)
        }
    }

    @Test(arguments: [ColorScheme.light, .dark]) func tasks(_ scheme: ColorScheme) async throws {
        let store = SampleRecordServer()
        store.set { ($0.records, $0.similar) = (Self.records(), ["Oil the bench": ["Oil the garden bench"]]) }
        let book = RecordBook(.tasks, store: store.store())
        await book.open()
        try await picture("tasks", scheme, size: CGSize(width: 420, height: 860)) { NavigationStack { TasksPage(book, server: URL(string: "https://sjel.example"), hour: 9, note: { _ in }) } }
        let projects = SampleRecordServer(SharedRecord(id: "home", name: "Home", revision: "1", fields: ["next": "Measure the shelf for the hall."]))
        let projectBook = RecordBook(.projects, store: projects.store())
        await projectBook.open()
        try await picture("tasks-project", scheme, size: CGSize(width: 420, height: 620)) { NavigationStack { TasksPage(book, projects: projectBook, project: "Home", hour: 9, note: { _ in }) } }
        try await picture("tasks-select", scheme, size: CGSize(width: 420, height: 860)) { NavigationStack { TasksPage(book, project: nil, openProject: "Home", selection: ["Oil the bench", "Book the ferry"], hour: 9, note: { _ in }) } }
        let defaults = UserDefaults(suiteName: "pictures-\(UUID().uuidString)")!
        try await picture("tasks-sort", scheme, size: CGSize(width: 480, height: 560)) {
            TaskSortSheet(book, tasks: TaskLists(book.records, now: .now).unsorted, goals: [], hour: 9, defaults: defaults)
        }
        let record = book.records.first { $0.name == "Call the harbour office" }!
        try await picture("task", scheme, size: CGSize(width: 480, height: 640)) {
            NavigationStack { RecordForm(RecordDraft(.tasks, record: record), book: book, first: ["status", "priority", "due", "remind_at", "minutes", "project", "goal"], hidden: ["closed_on"], noun: "Task", hour: 9) }
        }
    }

    @Test(arguments: [ColorScheme.light, .dark]) func eventsAndWeek(_ scheme: ColorScheme) async throws {
        func day(_ offset: Int) -> RecordValue { .text(PlanDate.text(day: Date.now.addingTimeInterval(Double(offset) * 86_400))) }
        func event(_ name: String, _ fields: [String: RecordValue]) -> SharedRecord { SharedRecord(id: name, name: name, revision: "1", fields: fields) }
        let server = SampleRecordServer(
            event("Tide & Salt", ["day": day(3), "time": "20:00", "venue": "Pier Hall", "city": "Lumen Bay", "price": "€24.50"]),
            event("Lantern week", ["day": day(12), "end_day": day(15), "verdict": "maybe", "city": "Salt Coast", "reason": "Only when the ferry runs"]),
            event("Harbour run", ["day": day(6), "time": "09:30", "verdict": "go", "city": "Lumen Bay"]), event("Glass fair", ["day": day(9), "verdict": "not"]))
        let events = RecordBook(.events, store: server.store()), store = SampleRecordServer()
        store.set { $0.records = Self.records() }
        let tasks = RecordBook(.tasks, store: store.store())
        await events.open()
        await tasks.open()
        try await picture("events", scheme, size: CGSize(width: 420, height: 760)) { NavigationStack { EventsPage(events, hour: 17) } }
        let busy = (0..<7).map { TodayFeed.Event(title: "Work", start: Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now.addingTimeInterval(Double($0) * 86_400))!, end: Calendar.current.date(bySettingHour: 10 + $0, minute: 0, second: 0, of: .now.addingTimeInterval(Double($0) * 86_400))!) }
        try await picture("week", scheme, size: CGSize(width: 420, height: 1000)) { NavigationStack { WeekReviewPage(tasks: tasks, events: events, calendarEvents: busy, hour: 17) } }
    }

    /// Each kind of hint under the open events, and the bar that asks for a reason.
    @Test(arguments: [ColorScheme.light, .dark]) func eventHints(_ scheme: ColorScheme) async throws {
        func day(_ offset: Int) -> RecordValue { .text(PlanDate.text(day: .now.addingTimeInterval(Double(offset) * 86_400))) }
        func event(_ name: String, _ fields: [String: RecordValue]) -> SharedRecord { SharedRecord(id: name, name: name, revision: "1", fields: fields) }
        let hall: [String: RecordValue] = ["venue": "Pier Hall", "city": "Lumen Bay", "kind": "music", "coordinates": .words(["40.1", "-8.0"])]
        func gig(_ name: String, _ fields: [String: RecordValue]) -> SharedRecord { event(name, hall.merging(fields) { $1 }) }
        let server = SampleRecordServer(
            gig("Tide & Salt", ["day": day(3), "time": "20:00", "price": "€24.50"]),
            event("Night of open studios", ["day": day(5), "time": "18:00", "city": "Lumen Bay", "coordinates": .words(["40.03", "-8.0"])]),
            event("Glass fair", ["day": day(9), "time": "10:00", "venue": "Dock 4", "kind": "exhibition"]),
            gig("Foam and brass", ["day": day(12), "time": "21:00", "verdict": "maybe", "reason": "Only when the ferry runs"]),
            gig("Harbour strings", ["day": day(-40), "verdict": "go"]), gig("Low water", ["day": day(-80), "verdict": "go", "reason": "Small room, good sound"]))
        let book = RecordBook(.events, store: server.store())
        await book.open()
        let start = Calendar.current.date(bySettingHour: 9, minute: 30, second: 0, of: .now.addingTimeInterval(9 * 86_400))!
        let home = SharedRecord(id: "home", name: "Flat", revision: "1", fields: ["kind": "home", "coordinates": .words(["40.0", "-8.0"])])
        let facts = EventFacts(calendar: [.init(title: "Dentist", start: start, end: start.addingTimeInterval(3600))], places: [home])
        try await picture("event-hints", scheme, size: CGSize(width: 420, height: 760)) { NavigationStack { EventsPage(book, hour: 17, facts: facts) } }
        try await picture("event-reason", scheme, size: CGSize(width: 420, height: 180)) {
            VStack(spacing: 0) {
                EventReasonBar(verdict: .not, reason: "") { _ in } close: {}
                EventReasonBar(verdict: .go, reason: "Small room, good sound") { _ in } close: {}
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(SjelSurface.canvas)
        }
    }

    /// Hosts the view in a window that is not on the screen, because lists do not draw in an `ImageRenderer`.
    /// Live glass would leave the whole picture empty, so the bars show their plain surface.
    func picture(_ name: String, _ scheme: ColorScheme, size: CGSize, @ViewBuilder _ view: () -> some View) async throws {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view().environment(\.colorScheme, scheme).environment(\.sjelDrawsGlass, false).frame(width: size.width, height: size.height))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let colors = Set((0..<40).flatMap { x in (0..<40).compactMap { y in image.colorAt(x: x * image.pixelsWide / 40, y: y * image.pixelsHigh / 40)?.description } })
        #expect(colors.count > 8, "\(name) is empty")
        guard let folder = ProcessInfo.processInfo.environment["SJEL_PICTURES"] else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try image.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "\(name)-\(scheme == .dark ? "dark" : "light").png"))
    }
}
#endif
