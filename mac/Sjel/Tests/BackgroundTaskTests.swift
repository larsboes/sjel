import Foundation
import Testing
@testable import Sjel

struct BackgroundTaskTests {
    private static func task(_ status: String, pid: String = "42", message: String = "", finished: String = "null",
                             total: Double = 70.1) throws -> BackgroundTask {
        try MusicTool.decode(BackgroundTask.self, from: Data("""
        {"id": "copy", "title": "Copy", "status": "\(status)", "pid": \(pid), "done": 12.4, "total": \(total), "unit": "GB",
         "message": "\(message)", "command": ["true"], "folder": "/", "log": "/copy.log", "started_at": 1.5, "finished_at": \(finished)}
        """.utf8))
    }

    @Test static func phases() throws {
        #expect(try task("running").phase(alive: { $0 == 42 }) == .running)
        #expect(try task("running", pid: "null").phase(alive: { _ in false }) == .running)
        #expect(try task("running").phase(alive: { _ in false }) == .attention("Ended early. Resume it."))
        #expect(try task("failed", message: "No space left").phase() == .attention("No space left"))
    }

    @Test static func aStoppedTaskLeavesAfterADayAndAFailedOneWaits() throws {
        let later = Date(timeIntervalSince1970: 1000 + 25 * 3600)
        let stopped = try task("stopped", message: "Stopped.", finished: "1000")
        #expect(stopped.phase(now: Date(timeIntervalSince1970: 1000 + 3600)) == .attention("Stopped."))
        #expect(stopped.phase(now: later) == nil)
        #expect(try task("failed", message: "No space left", finished: "1000").phase(now: later) == .attention("No space left"))
    }

    @Test static func aFinishedTaskStaysForADay() throws {
        let done = try task("done", finished: "1000")
        #expect(done.phase(now: Date(timeIntervalSince1970: 1000 + 8 * 3600)) == .complete)
        #expect(done.phase(now: Date(timeIntervalSince1970: 1000 + 25 * 3600)) == nil)
    }

    @Test static func amountNeedsATotal() throws {
        let amount = try #require(try task("running").amount)
        #expect(amount.contains("12") && amount.hasSuffix("GB"))
        #expect(try task("running", total: 0).amount == nil)
    }

    @Test static func loadsOnlyReadableStateFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "background-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(BackgroundTask.load(from: folder.appending(path: "missing")).isEmpty)
        try Data("{".utf8).write(to: folder.appending(path: "broken.json"))
        try Data("log".utf8).write(to: folder.appending(path: "copy.log"))
        try Data("""
        {"id": "copy", "title": "Copy", "status": "running", "pid": 1, "done": 0, "total": 0, "unit": "", "message": "", "finished_at": null}
        """.utf8).write(to: folder.appending(path: "copy.json"))
        #expect(BackgroundTask.load(from: folder).map(\.id) == ["copy"])
    }
}
