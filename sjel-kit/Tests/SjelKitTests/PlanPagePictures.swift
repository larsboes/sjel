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
            task("Call the harbour office", ["due": day(0), "remind_at": .text("\(PlanDate.text(day: now.addingTimeInterval(86_400)))T09:00")]),
            task("Book the ferry", ["due": day(3), "project": "Trip"]), task("Sort the tide photos", ["priority": "soon"]),
            task("Oil the bench", ["project": "Home"]), task("Read about lenses", [:]),
            task("A map of every lighthouse", ["status": "idea"]), task("Film the storm from the pier", ["status": "idea", "project": "Salt Coast film"]),
            task("Return the lamp", ["status": "done", "closed_on": day(-1)])
        ]
    }

    @Test(arguments: [ColorScheme.light, .dark]) func tasks(_ scheme: ColorScheme) async throws {
        let store = SampleRecordServer()
        store.set { $0.records = Self.records() }
        let book = RecordBook(.tasks, store: store.store())
        await book.open()
        try await picture("tasks", scheme, size: CGSize(width: 420, height: 860)) { NavigationStack { TasksPage(book, hour: 9, note: { _ in }) } }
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

    /// Hosts the view in a window that is not on the screen, because lists do not draw in an `ImageRenderer`.
    func picture(_ name: String, _ scheme: ColorScheme, size: CGSize, @ViewBuilder _ view: () -> some View) async throws {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view().environment(\.colorScheme, scheme).frame(width: size.width, height: size.height))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        #expect(image.pixelsHigh > 100)
        guard let folder = ProcessInfo.processInfo.environment["SJEL_PICTURES"] else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try image.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "\(name)-\(scheme == .dark ? "dark" : "light").png"))
    }
}
#endif
