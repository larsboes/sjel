import XCTest
@testable import SoundscapeKit

@MainActor
final class CriticalWakeTests: XCTestCase {
    func testCalendarDepartureArmsFixedStartAndDeadlineEvenForAShortNight() async throws {
        let times = try makeTimes()
        let fixture = try Fixture(event: MorningEvent(title: "Drive to airport", start: times.departure))
        defer { fixture.cleanUp() }
        let night = fixture.night
        let backup = fixture.backup
        let player = fixture.player

        await night.refreshCalendar(now: times.bedtime)
        XCTAssertEqual(night.movingEvent(now: times.bedtime)?.start, times.departure)
        let preview = night.previewPlan(now: times.bedtime)
        XCTAssertEqual(preview.windowEnd, times.deadline)
        XCTAssertEqual(preview.fixedStart, times.firstAlarm)
        XCTAssertNil(preview.targetCycle)
        let wrist = WristNight(plan: preview, allowEarly: true)
        XCTAssertEqual(wrist.wakeAnchor, times.firstAlarm)
        XCTAssertEqual(WristNight.decode(wrist.encoded())?.plan.fixedStart, times.firstAlarm)
        XCTAssertNil(WakeRule.decide(now: times.firstAlarm.addingTimeInterval(-1), plan: preview, restless: true))
        XCTAssertEqual(WakeRule.decide(now: times.firstAlarm, plan: preview, restless: false), .fixedStart)

        night.startNight(player: player, now: times.bedtime)
        XCTAssertNil(night.confirmedBackup, "A request is not confirmation")
        await waitUntil { night.confirmedBackup != nil && !night.armingBackup }
        XCTAssertEqual(night.confirmedBackup?.first, times.firstAlarm)
        XCTAssertEqual(night.confirmedBackup?.followUp, times.deadline)

        night.wakeFromWrist(.cycleEnd, now: times.firstAlarm.addingTimeInterval(-1))
        XCTAssertNotEqual(night.phase, .waking, "A stale wrist message must not move Critical Wake earlier")
        night.tick(player: player, now: times.firstAlarm)
        XCTAssertEqual(night.wakeReason, .fixedStart)
        XCTAssertTrue(player.wakeChimeActive)
        XCTAssertEqual(backup.requests.count, 1, "Starting the chime must not replace the two system alarms")

        night.stop(player: player, now: times.firstAlarm)
        await waitUntil { backup.cancelCount == 1 }
        XCTAssertNil(night.confirmedBackup)
        XCTAssertFalse(night.criticalWakeTonight)
    }

    func testFailedCalendarReplanShowsPreviousConfirmedAlarm() async throws {
        let times = try makeTimes()
        let fixture = try Fixture(event: MorningEvent(title: "Drive to airport", start: times.departure))
        defer { fixture.cleanUp() }
        let night = fixture.night
        let backup = fixture.backup
        let manualDeadline = night.usualWake(after: times.bedtime)
        backup.rejectRequest = 2

        // The calendar read completes after Start Night, so the system first arms the manual plan.
        night.startNight(player: fixture.player, now: times.bedtime)
        await waitUntil { night.backupError != nil && !night.armingBackup }
        XCTAssertEqual(night.plan?.fixedStart, times.firstAlarm)
        XCTAssertEqual(backup.requests.count, 2)
        XCTAssertEqual(backup.requests.last?.followUp, times.deadline)
        XCTAssertEqual(night.confirmedBackup?.followUp, manualDeadline)
        XCTAssertEqual(backup.active, night.confirmedBackup)
        XCTAssertEqual(backup.cancelCount, 0)
        night.stop(player: fixture.player, now: times.bedtime)
        await waitUntil { backup.cancelCount == 1 }
    }

    func testStoppingWhileSystemAlarmIsArmingCancelsAfterTheRequestSettles() async throws {
        let times = try makeTimes()
        let fixture = try Fixture(event: MorningEvent(title: "Drive to airport", start: times.departure))
        defer { fixture.cleanUp() }
        let night = fixture.night
        let backup = fixture.backup
        night.useCalendar = false
        backup.suspendScheduling = true
        night.startNight(player: fixture.player, now: times.bedtime)
        await waitUntil { backup.waiting }
        night.stop(player: fixture.player, now: times.bedtime)
        XCTAssertEqual(backup.cancelCount, 0, "Cancel must not run ahead of an in-flight schedule")
        backup.finishScheduling()
        await waitUntil { backup.cancelCount == 1 }
        XCTAssertNil(backup.active)
        XCTAssertNil(night.confirmedBackup)
    }

    func testStartingAfterTheWindowOpensDoesNotScheduleInThePast() throws {
        let times = try makeTimes()
        let plan = WakePlan(onset: times.bedtime, cycleMinutes: 90, windowStart: times.firstAlarm,
                            windowEnd: times.deadline, startsAtOpening: true)
        let late = times.firstAlarm.addingTimeInterval(60)
        let schedule = try XCTUnwrap(SleepBackupSchedule.forNight(plan, now: late))
        XCTAssertGreaterThan(schedule.first, late)
        XCTAssertLessThan(schedule.first, times.deadline)
        XCTAssertEqual(schedule.followUp, times.deadline)
        XCTAssertNil(SleepBackupSchedule.forNight(plan, now: times.deadline))
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) async {
        for _ in 0..<100 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), "Expected alarm operation to settle", line: line)
    }

    private func makeTimes() throws -> (bedtime: Date, firstAlarm: Date, deadline: Date, departure: Date) {
        let calendar = Calendar.current
        let day = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: Date())))
        func at(_ hour: Int, _ minute: Int) throws -> Date {
            try XCTUnwrap(calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day))
        }
        return try (at(1, 0), at(2, 45), at(3, 30), at(4, 15))
    }

    @MainActor private final class Backup: SleepBackupAlarm {
        struct Denied: Error {}

        var rejectRequest: Int?
        var suspendScheduling = false
        private var pendingSchedule: CheckedContinuation<Void, Never>?
        var waiting: Bool { pendingSchedule != nil }
        private(set) var requests: [SleepBackupSchedule] = []
        private(set) var active: SleepBackupSchedule?
        private(set) var cancelCount = 0

        func schedule(_ schedule: SleepBackupSchedule) async throws {
            requests.append(schedule)
            if requests.count == rejectRequest { throw Denied() }
            if suspendScheduling { await withCheckedContinuation { pendingSchedule = $0 } }
            active = schedule
        }

        func finishScheduling() {
            pendingSchedule?.resume()
            pendingSchedule = nil
        }

        func cancel() async {
            cancelCount += 1
            active = nil
        }
    }

    @MainActor private struct Fixture {
        let night: SleepCycleController
        let player: SoundscapePlayer
        let backup = Backup()
        let suite = "critical-wake-\(UUID())"
        let directory = FileManager.default.temporaryDirectory.appending(path: "critical-wake-\(UUID())")

        init(event: MorningEvent) throws {
            let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
            player = SoundscapePlayer(presetStore: SoundscapePresetStore(fileURL: directory.appending(path: "presets.json")),
                                      sharedStore: SoundscapeSharedStore(fileURL: directory.appending(path: "shared.json")),
                                      profileStore: PersonalSoundscapeProfileStore(fileURL: directory.appending(path: "profile.json")),
                                      defaults: defaults)
            night = SleepCycleController(logStore: NightLogStore(fileURL: directory.appending(path: "nights.json")),
                                         defaults: defaults, readMorningEvent: { start, end in
                start <= event.start && event.start < end ? event : nil
            })
            night.useCalendar = true
            night.readyMinutes = 45
            night.criticalWakeTonight = true
            night.backupAlarm = backup
        }

        func cleanUp() {
            UserDefaults(suiteName: testSuite(suite))?.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
