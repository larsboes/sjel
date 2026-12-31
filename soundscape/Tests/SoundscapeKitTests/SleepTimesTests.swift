import SleepCore
@testable import SoundscapeKit
@testable import SoundscapeUI
import SwiftUI
import Testing

@Suite("Sleep times")
@MainActor
struct SleepTimesTests {
    private let center = CGPoint(x: 144, y: 144)
    private let radius: CGFloat = 123

    private func grip(_ minutes: Int, _ times: SleepTimes) -> SleepDialScale.Grip? {
        SleepDialScale.grip(at: SleepDialScale.point(minutes, center: center, radius: radius), times: times, center: center, radius: radius, reach: 34)
    }

    @Test("A night counts across midnight, and the bedtime for full cycles leaves room for them")
    func length() {
        #expect(SleepTimes(bed: 23 * 60, wake: 7 * 60).length == 8 * 60)
        #expect(SleepTimes(bed: 60, wake: 7 * 60).length == 6 * 60)
        let profile = SleepCycleController.isolated().profile
        for cycles in 4...6 {
            let wake = 6 * 60 + 35
            let times = SleepTimes(bed: SleepTimes.bed(for: cycles, wake: wake, profile: profile), wake: wake)
            #expect(times.cycles(profile) == cycles)
            #expect(times.bed.isMultiple(of: 5))
        }
    }

    @Test("A finger moves the end it holds, or the whole night, and stops before a slip")
    func dial() throws {
        let night = SleepTimes(bed: 23 * 60, wake: 7 * 60)
        for minutes in [0, 5, 23 * 60 + 55, 12 * 60] {
            #expect(SleepDialScale.minutes(at: SleepDialScale.point(minutes, center: center, radius: radius), center: center) == minutes)
        }
        let bed = try #require(grip(23 * 60, night)), wake = try #require(grip(7 * 60, night)), both = try #require(grip(3 * 60, night))
        #expect(grip(15 * 60, night) == nil, "The day takes no finger")
        #expect(SleepDialScale.moved(night, grip: bed, to: 30) == SleepTimes(bed: 30, wake: 7 * 60))
        #expect(SleepDialScale.moved(night, grip: wake, to: 8 * 60) == SleepTimes(bed: 23 * 60, wake: 8 * 60))
        #expect(SleepDialScale.moved(night, grip: both, to: 4 * 60 + 30) == SleepTimes(bed: 30, wake: 8 * 60 + 30))
        #expect(SleepDialScale.moved(night, grip: bed, to: 23 * 60) == night, "Back at the start is the first night again")
        #expect(SleepDialScale.moved(night, grip: bed, to: 6 * 60) == nil, "One hour is not a night")
    }

    @Test("A saved plan keeps the length of the night, and the times survive a restart")
    func plan() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sleep-times-\(UUID())")
        let defaults = try #require(UserDefaults(suiteName: testSuite("sleep-times-\(UUID())")))
        let make = { SleepCycleController(logStore: NightLogStore(fileURL: folder.appending(path: "nights.json")), defaults: defaults) }
        let night = make()
        #expect(night.bedMinutes == nil)
        #expect(night.times.cycles(night.profile) == 5, "Without a bedtime of mine, five cycles fit")
        night.times = SleepTimes(bed: 22 * 60 + 40, wake: 6 * 60 + 40)
        #expect(night.wakeHour == 6 && night.wakeMinute == 40)
        let early = try #require(night.alarmPresets.first { $0.hour * 60 + $0.minute != 6 * 60 + 40 })
        night.applyAlarmPreset(early)
        #expect(night.uses(early))
        #expect(night.times.length == 8 * 60)
        #expect(make().times == night.times)
    }

    @Test("Start waits for the evening")
    func evening() throws {
        let night = SleepCycleController.isolated()
        night.times = SleepTimes(bed: 23 * 60, wake: 7 * 60)
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_750_000_000))
        let at = { (hour: Int, minute: Int) in try #require(Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day)) }
        #expect(try !night.isNearBedtime(at(12, 0)))
        #expect(try !night.isNearBedtime(at(19, 55)))
        #expect(try night.isNearBedtime(at(20, 5)))
        #expect(try night.isNearBedtime(at(2, 0)))
        #expect(try !night.isNearBedtime(at(7, 5)))
        #expect(try night.plannedBedtime(now: at(12, 0)) == at(23, 0))
    }

    @Test("The bedtime of another device waits while a night runs")
    func sync() throws {
        let night = SleepCycleController.isolated(), player = SoundscapePlayer.isolated()
        #expect(night.applySyncedBedtime(22 * 60))
        #expect(night.times.bed == 22 * 60)
        night.startNight(player: player)
        defer { night.stop(player: player) }
        #expect(!night.applySyncedBedtime(21 * 60))
        #expect(night.times.bed == 22 * 60)
    }
}
