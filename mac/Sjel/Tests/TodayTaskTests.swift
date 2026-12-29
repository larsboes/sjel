import Foundation
import RoomsKit
import SjelKit
import Testing
@testable import Sjel

enum TodayTaskTests {
    @Test static func main() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appending(path: "Projects/Example")
        let folder = project.appending(path: "Tasks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("---\npriority: 2\n---\n".utf8).write(to: project.appending(path: "Example.md"))
        func task(_ name: String, _ fields: String, status: String = "open") throws {
            let text = "---\ntype: task\nstatus: \(status)\n\(fields)\n---\nstatus: open\n"
            try Data(text.utf8).write(to: folder.appending(path: name + ".md"))
        }
        try task("Overdue", "priority: 3\ndue: 2026-01-01")
        try task("Now", "priority: 1")
        try task("Inherited", "due: 2026-01-02")
        try task("Doing", "due: invalid", status: "doing")
        try task("Later", "priority: 3")
        try task("Closed", "priority: 1", status: "done")
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "Link.md"), withDestinationURL: folder.appending(path: "Now.md"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = Date(timeIntervalSince1970: 1767355200)
        let tasks = TodayTask.load(root: root, now: now, calendar: calendar)!
        #expect(tasks.map(\.title) == ["Overdue", "Now", "Inherited", "Doing", "Later"])
        #expect(tasks[2].relativePath == "Projects/Example/Tasks/Inherited.md")
        #expect(tasks[2].priority == 2 && tasks[2].deadline(now: now, calendar: calendar) == "Today")
        #expect(tasks[3].due == nil && tasks[3].doing)

        // A project inside another one keeps its own name and priority.
        let inner = root.appending(path: "Projects/Example/Inner")
        try FileManager.default.createDirectory(at: inner.appending(path: "Tasks"), withIntermediateDirectories: true)
        try Data("---\npriority: 1\n---\n".utf8).write(to: inner.appending(path: "Inner.md"))
        let nested = inner.appending(path: "Tasks/Nested.md")
        try Data("---\ntype: task\nstatus: open\n---\n".utf8).write(to: nested)
        let found = TodayTask.load(root: root, now: now, calendar: calendar)!.first { $0.title == "Nested" }
        #expect(found?.project == "Inner" && found?.priority == 1)
        try FileManager.default.removeItem(at: inner)

        // Edits write plain scalars, refuse a stale view and undo byte for byte.
        let note = folder.appending(path: "Edit.md")
        let original = "---\ntype: task\nstatus: open\ndue:\npriority: 2\n---\n\n- [ ] status: open\n"
        try Data(original.utf8).write(to: note)
        let previous = try TaskNoteEdit.apply(["status": "done", "due": "2026-12-20"], expecting: ["status": "open"], to: note)
        #expect(previous == ["status": "open", "due": ""])
        let edited = try String(contentsOf: note, encoding: .utf8)
        #expect(edited == "---\ntype: task\nstatus: done\ndue: 2026-12-20\npriority: 2\n---\n\n- [ ] status: open\n", "\(edited)")
        do {
            try TaskNoteEdit.apply(["status": "doing"], expecting: ["status": "open"], to: note)
            preconditionFailure("A stale edit must not write.")
        } catch TaskNoteEdit.Failure.changedElsewhere(let key) { #expect(key == "status") }
        try TaskNoteEdit.apply(previous, expecting: ["status": "done", "due": "2026-12-20"], to: note)
        let restored = try String(contentsOf: note, encoding: .utf8)
        #expect(restored == original, "\(restored)")
        #expect(TodayTask.load(root: root, now: now, calendar: calendar)!.contains { $0.title == "Edit" })

        print("Passed TodayTaskTests: deadlines, priority inheritance, status, symlinks and undoable edits.")
    }

    @Test static func tasksOfTheWebAppJoinTheNotes() async throws {
        let app = URL(string: "https://sjel.example")!
        let server = SampleRecordServer(
            SharedRecord(id: "a", name: "Paint", revision: "1", fields: ["project": "Shed", "priority": "now", "due": "2030-01-05"]),
            SharedRecord(id: "b", name: "Sand, then oil", revision: "1", fields: ["status": "doing"]),
            SharedRecord(id: "c", name: "Sweep", revision: "1", fields: ["status": "done"])
        )
        let store = server.store()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Projects/Garden/Tasks")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("---\ntype: task\nstatus: open\npriority: 2\n---\n".utf8).write(to: folder.appending(path: "Water.md"))
        func all() async -> [TodayTask] { await TodayTask.all(root: root, store: store, app: app) ?? [] }
        func fields(_ id: String) -> [String: RecordValue]? { server.record(id)?.fields }

        #expect(await all().map(\.title) == ["Water"])
        try await store.refresh(.tasks)
        let tasks = await all()
        #expect(tasks.map(\.title) == ["Paint", "Water", "Sand, then oil"])
        #expect(tasks[0].url.absoluteString == "https://sjel.example/tasks/a" && tasks[0].project == "Shed")
        #expect(tasks[2].doing && tasks[2].snoozeID == "task:b" && tasks[1].snoozeID == "task:Projects/Garden/Tasks/Water.md")

        // Two changes in a row. The second starts from the version that the first made.
        _ = try await tasks[0].save(["status": "doing"], store: store)
        let started = try #require(await all().first { $0.title == "Paint" })
        #expect(started.doing)
        _ = try await started.save(["due": ""], store: store)
        #expect(fields("a")?["due"] == nil && fields("a")?["status"] == "doing")

        // A finished task leaves the list, and undo brings it back.
        let done = try await tasks[2].save(["status": "done"], store: store)
        #expect(await all().map(\.title) == ["Paint", "Water"])
        try await done()
        #expect(await all().count == 3 && fields("b")?["status"] == "doing")

        // Without a connection the change waits, and its undo too.
        server.set { $0.line = .down }
        let sand = try #require(await all().first { $0.title == "Sand, then oil" })
        let waiting = try await sand.save(["status": "done"], store: store)
        #expect(await all().count == 2)
        try await waiting()
        #expect(await all().count == 3)
        server.set { $0.line = .up }
        try await store.refresh(.tasks)
        #expect(fields("b")?["status"] == "doing")
        #expect(try await store.problems().isEmpty)

        // Another device finished it first.
        let old = try #require(await all().first { $0.title == "Sand, then oil" })
        server.change("b", ["status": "done"])
        await #expect(throws: RecordStore.Failure.stale) { _ = try await old.save(["status": "open"], store: store) }
    }
}
