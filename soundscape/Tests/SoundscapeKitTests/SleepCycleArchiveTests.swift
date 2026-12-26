import Foundation
import XCTest
@testable import SoundscapeKit

final class SleepCycleArchiveTests: XCTestCase {
    func testReadsWallClockTimesAndKeepsSeparateSessionsOnSameDate() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "sleep-cycle-history.json")
        let json = """
            [
                {"start":"2024-10-27 02:30:00","end":"2024-10-27 08:00:00","qualityPercent":81,"regularityPercent":-1,
                 "asleepSeconds":16810.5,"inBedSeconds":19800,"onsetSeconds":600,
                 "awakeSeconds":3000,"dreamSeconds":1200,"lightSeconds":11600,"deepSeconds":4000,"snoreSeconds":20},
                {"start":"2024-10-27 02:30:00","end":"2024-10-27 03:00:00","qualityPercent":12,"regularityPercent":60,
                 "asleepSeconds":1600,"inBedSeconds":1800,"onsetSeconds":200,
                 "awakeSeconds":200,"dreamSeconds":0,"lightSeconds":1600,"deepSeconds":0,"snoreSeconds":0}
            ]
            """
        try Data(json.utf8).write(to: url)

        let sessions = try SleepCycleArchive.load(from: url)
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(Set(sessions.map(\.id)).count, 2)
        XCTAssertEqual(sessions.first?.start, "2024-10-27 02:30:00")
        XCTAssertEqual(sessions.first?.asleepSeconds, 16810.5)
        XCTAssertEqual(sessions.first?.qualityPercent, 81)
        XCTAssertEqual(sessions.first?.regularityPercent, -1)
    }

    @MainActor
    func testArchiveSitsNextToTheControllersNightLog() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suiteName = "sleep-cycle-archive-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suiteName)))
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }
        let night = SleepCycleController(logStore: NightLogStore(fileURL: folder.appending(path: "nights.json")),
                                         defaults: defaults)

        XCTAssertEqual(night.sleepCycleArchiveURL, folder.appending(path: "sleep-cycle-history.json"),
                       "A test controller must not read the real Application Support archive")
        XCTAssertFalse(night.hasSleepCycleArchive)
        try Data("[]".utf8).write(to: night.sleepCycleArchiveURL)
        XCTAssertTrue(night.hasSleepCycleArchive)
    }
}
