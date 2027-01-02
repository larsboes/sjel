import Foundation
import Observation
#if DEBUG
import Synchronization
#endif

/// The records about time and choices, one book for each kind, for all screens of an app.
@MainActor @Observable
public final class PlanBooks {
    public let tasks, projects, events, goals, pins, outfits, items, places: RecordBook
    /// The record that a link names. Its page opens it once.
    public var chosenTask: String?
    public var chosenEvent: String?
    public var chosenGoal: String?
    /// A record that the map opens with, such as `event:<id>`.
    public var chosenOnMap: String?

    /// Keeps what a link names until its page shows it.
    public func choose(_ route: SjelRoute) {
        switch route {
        case .task(let id): chosenTask = id
        case .event(let id): chosenEvent = id
        case .goal(let id): chosenGoal = id
        case .map(let record): chosenOnMap = record
        default: break
        }
    }
    /// The Mac shows the copy of Apple Reminders over the task page. ⌘K opens it too.
    public var copiesReminders = false
    public let store: RecordStore?
    /// When the owner works and has time.
    public let hours: SavedAnswerModel<PlanHours>

    public init(_ store: RecordStore?, hours: SavedAnswer<PlanHours>? = nil) {
        self.store = store
        self.hours = SavedAnswerModel(hours)
        func book(_ kind: RecordKind) -> RecordBook { RecordBook(kind, store: store) }
        (tasks, projects, events, goals, pins, outfits, items, places) = (book(.tasks), book(.projects), book(.events), book(.goals), book(.pins), book(.outfits), book(.items), book(.places))
    }

    /// Sends what the share sheet could not send. The screens load after it, so they show the new records.
    public func sendShared(_ queue: SharedItemQueue = SharedItemQueue()) async {
        guard let store else { return }
        let problems = await queue.sendAll(to: store)
        if !problems.isEmpty { tasks.fail(problems.joined(separator: "\n")) }
    }

    /// Sends what waits and loads what the first screens need.
    public func refresh() async {
        await tasks.open()
        await events.open()
        await goals.open()
    }

    /// Saves a line without a screen: Siri, the Action button and Shortcuts. It returns what it did.
    /// - Parameter note: writes a line that is no task into the vault.
    public static func capture(_ text: String, kind asked: PlanCapture.Kind?, store: RecordStore?, note: (String) throws -> Void) async throws -> String {
        let (said, words) = PlanCapture.said(text)
        let kind = asked ?? said ?? .task
        guard kind != .note else {
            try note(words)
            return "Noted."
        }
        guard let store else { throw RecordStore.Failure.unreachable }
        let capture = PlanCapture(words)
        // The first capture on a new device has no copy yet, so it loads one.
        if await !store.canEdit(.tasks) { try? await store.refresh(.tasks) }
        _ = try await store.create(.tasks, name: capture.recordName, values: capture.values(kind))
        let when = [capture.day.map { PlanDate.label($0, now: .now) }, capture.time.map { String(format: "%d:%02d", $0 / 60, $0 % 60) }].compactMap(\.self).joined(separator: ", ")
        return "\(kind.title) saved: \(capture.recordName)\(when.isEmpty ? "" : ", \(when)")."
    }
}

extension PlanBooks {
    /// Reads an event page and saves it without a verdict, so it waits under **Go or not?**. The same link counts once.
    public static func addEvent(_ link: URL, store: RecordStore?, reader: EventPageReader = EventPageReader()) async throws -> String {
        guard let store else { throw RecordStore.Failure.unreachable }
        if await !store.canEdit(.events) { try? await store.refresh(.events) }
        if let known = try await store.records(.events).first(where: { $0.fields["url"]?.text == link.absoluteString }) { return "Already saved: \(known.name)" }
        let found = try await reader.read(link)
        let name = found.name.isEmpty ? link.host() ?? "Event" : found.name
        _ = try await store.create(.events, name: name, values: found.values)
        let day = found.values["day"]?.text.flatMap { PlanDate.day($0) }.map { ", " + PlanDate.label($0, now: .now) } ?? ""
        return "Saved: \(name)\(day). Go or not?"
    }
}

extension PlanCapture {
    /// `Idea: a shelf` and `Notiz: …` say the kind themselves. Returns the words without it.
    public static func said(_ text: String) -> (Kind?, String) {
        let names: [String: Kind] = ["idea": .idea, "idee": .idea, "note": .note, "notiz": .note, "task": .task, "todo": .task, "aufgabe": .task]
        guard let colon = text.firstIndex(of: ":"), let kind = names[text[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] else { return (nil, text) }
        return (kind, text[text.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// One alert for a task.
public struct TaskAlert: Equatable, Sendable, Identifiable {
    public let id, title, detail: String
    public let at: Date

    /// The next alerts of open tasks. iOS keeps at most 64 for an app, and other parts of Sjel need some.
    public static func plan(_ records: [SharedRecord], now: Date, limit: Int = 40, calendar: Calendar = .current) -> [TaskAlert] {
        records.compactMap { PlanTask($0, calendar: calendar) }
            .filter { $0.state.isActive && ($0.remindAt ?? .distantPast) > now }
            .sorted { ($0.remindAt!, $0.title) < ($1.remindAt!, $1.title) }
            .prefix(limit)
            .map { task in
                TaskAlert(id: task.id, title: task.title, detail: [task.project, task.minutes.map(sjelDuration) ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), at: task.remindAt!)
            }
    }
}

/// One alert for a task on arriving at a place.
public struct TaskPlaceAlert: Equatable, Sendable, Identifiable {
    /// A building with its street. A smaller circle can be missed by the iPhone.
    public static let radius = 150.0
    public let id, title, detail: String
    public let place: RoutePoint

    /// The open tasks with a place, the most important first. A task with a later day waits for it. iOS watches at most 20 places for an app.
    public static func plan(_ records: [SharedRecord], places: [SharedRecord], now: Date, limit: Int = 15, calendar: Calendar = .current) -> [TaskPlaceAlert] {
        let points = Dictionary(places.compactMap { place in place.point.map { (place.id, $0) } }) { first, _ in first }
        let today = calendar.startOfDay(for: now)
        let open = records.compactMap { PlanTask($0, calendar: calendar) }.filter { $0.state.isActive && ($0.due ?? today) <= today }
        return PlanTask.inOrder(open, now: now, calendar: calendar).compactMap { task in
            guard let place = task.remindPlace.flatMap({ points[$0] }) else { return nil }
            return TaskPlaceAlert(id: task.id, title: task.title, detail: ["At \(place.name)", task.project].filter { !$0.isEmpty }.joined(separator: " · "), place: place)
        }.prefix(limit).map(\.self)
    }
}

#if DEBUG
/// Invented records of each kind, for the previews and the UI tests.
public enum PlanSample {
    public static func tasks(_ now: Date = .now) -> [SharedRecord] {
        [
            record(1, "Water the olive tree", ["due": day(-2, now), "minutes": 10, "project": "Home"]),
            record(2, "Write the opening scene", ["status": "doing", "minutes": 90, "project": "Salt Coast film"]),
            record(3, "Call the harbour office", ["due": day(0, now), "remind_at": .text("\(PlanDate.text(day: now.addingTimeInterval(86_400)))T09:00")]),
            record(4, "Book the ferry", ["due": day(3, now), "project": "Trip"]), record(5, "Sort the tide photos", ["priority": "soon"]),
            record(6, "Oil the bench", ["project": "Home"]), record(7, "Read about lenses", [:]),
            record(8, "A map of every lighthouse", ["status": "idea"]), record(9, "Film the storm from the pier", ["status": "idea", "project": "Salt Coast film"]),
            record(10, "Return the lamp", ["status": "done", "closed_on": day(-1, now)]),
            record(11, "Choose the harbour shots", ["goal": .text(id(41)), "project": "Salt Coast film"]), record(12, "Record the wind", ["status": "done", "goal": .text(id(41)), "closed_on": day(-20, now)]),
            record(13, "Swim twice a week", ["status": "doing", "goal": .text(id(42))])
        ]
    }
    public static func projects() -> [SharedRecord] {
        [record(61, "Home", ["next": "Measure the shelf for the hall."]), record(62, "Salt Coast film", ["next": "Choose the harbour shots", "priority": 1])]
    }
    public static func goals(_ now: Date = .now) -> [SharedRecord] {
        let year = Calendar.current.component(.year, from: now)
        return [
            record(41, "Finish the Salt Coast film", ["focus": "yes", "area": "making", "by": .text("\(year)"), "why": "The summer that started it", "cover": .text(id(51))]),
            record(42, "Swim to the lighthouse", ["focus": "yes", "area": "body", "by": .text("\(year + 1)"), "done_when": "One kilometre in open water"]),
            record(43, "Learn to bake rye bread", ["area": "home", "by": .text("\(year + 1)")]), record(44, "A small darkroom", ["area": "home"]),
            record(45, "Read twelve novels", ["status": "done", "area": "mind", "by": .text("\(year)")])
        ]
    }
    public static func id(_ number: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", number) }
    public static func events(_ now: Date = .now) -> [SharedRecord] {
        [
            record(21, "Tide & Salt", ["day": day(3, now), "time": "20:00", "venue": "Pier Hall", "city": "Lumen Bay", "price": "€24.50", "coordinates": .words(["36.7", "-4.4"])]),
            record(22, "Lantern week", ["day": day(12, now), "end_day": day(15, now), "verdict": "maybe", "city": "Salt Coast", "reason": "Only when the ferry runs", "coordinates": .words(["37.4", "-6.0"])]),
            record(23, "Harbour run", ["day": day(6, now), "time": "09:30", "verdict": "go", "city": "Lumen Bay", "coordinates": .words(["36.8", "-4.1"])]),
            record(24, "Glass fair", ["day": day(9, now), "verdict": "not"])
        ]
    }
    public static func record(_ number: Int, _ name: String, _ fields: [String: RecordValue], text: String = "") -> SharedRecord {
        SharedRecord(id: id(number), name: name, revision: "1", fields: fields, text: text)
    }
    public static func day(_ offset: Int, _ now: Date = .now) -> RecordValue { .text(PlanDate.text(day: now.addingTimeInterval(Double(offset) * 86_400))) }

    private final class LastKind: Sendable { let name = Mutex("") }

    /// One stand-in server for each kind. A kind without records starts empty.
    public static func send(_ records: [RecordKind: [SharedRecord]]) -> RecordStore.Send {
        let servers = Dictionary(uniqueKeysWithValues: RecordKind.allCases.map { kind in
            let server = SampleRecordServer()
            server.set { $0.records = records[kind] ?? [] }
            return (kind.rawValue, server)
        })
        // The address of an undo names no kind, so it goes where the last change went.
        let last = LastKind()
        return { request in
            let kind = request.url?.pathComponents.first { servers[$0] != nil }
            if let kind, request.httpMethod != "GET" { last.name.withLock { $0 = kind } }
            guard let server = servers[kind ?? last.name.withLock { $0 }] else { throw URLError(.unsupportedURL) }
            return try await server.send(request)
        }
    }
}
#endif
