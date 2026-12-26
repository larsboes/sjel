import XCTest
@testable import SleepCore
@testable import SoundscapeKit

final class DawnRampTests: XCTestCase {
    private let target = Date(timeIntervalSince1970: 1_800_000_000)

    func testRampRisesOverThirtyMinutesBeforeTarget() {
        XCTAssertNil(DawnRamp.brightness(now: target.addingTimeInterval(-31 * 60), target: target, waking: false))
        XCTAssertEqual(DawnRamp.brightness(now: target.addingTimeInterval(-30 * 60), target: target, waking: false), 1)
        XCTAssertEqual(DawnRamp.brightness(now: target.addingTimeInterval(-15 * 60), target: target, waking: false), 50)
        XCTAssertEqual(DawnRamp.brightness(now: target, target: target, waking: false), 100)
        XCTAssertEqual(DawnRamp.brightness(now: target.addingTimeInterval(600), target: target, waking: false), 100)
    }

    func testWakeIsFullBrightnessEvenBeforeTheRamp() {
        XCTAssertEqual(DawnRamp.brightness(now: target.addingTimeInterval(-2 * 3600), target: target, waking: true), 100)
    }

    func testRampFollowsAnEarlierTarget() {
        let now = target.addingTimeInterval(-20 * 60)
        XCTAssertEqual(DawnRamp.brightness(now: now, target: target, waking: false), 33)
        XCTAssertEqual(DawnRamp.brightness(now: now, target: target.addingTimeInterval(-10 * 60), waking: false), 67)
    }

    @MainActor
    func testOvernightTickReportsTheRampAndNapsDoNot() throws {
        let suiteName = "dawn-ramp-test-\(UUID())"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }
        let logURL = FileManager.default.temporaryDirectory.appending(path: "dawn-ramp-\(UUID()).json")
        let controller = SleepCycleController(logStore: NightLogStore(fileURL: logURL), defaults: defaults)
        let player = SoundscapePlayer.isolated()
        var levels: [Int?] = []
        controller.onDawnLevel = { levels.append($0) }

        let start = Date(timeIntervalSince1970: 1_800_000_000)
        controller.startNight(player: player, now: start)
        let plan = try XCTUnwrap(controller.plan)
        controller.tick(player: player, now: start.addingTimeInterval(60))
        controller.tick(player: player, now: plan.target.addingTimeInterval(-15 * 60))
        XCTAssertEqual(levels.first, .some(nil), "Before the ramp the light gets nil.")
        XCTAssertTrue(levels.contains(where: { $0 != nil }), "The ramp reached the light before the target.")
        controller.stop(player: player, now: start.addingTimeInterval(120))

        levels = []
        controller.startNap(kind: .powerNap, minutes: 30, headphoneOnly: false, player: player, now: start)
        controller.tick(player: player, now: start.addingTimeInterval(25 * 60))
        XCTAssertEqual(levels.count, 0, "Naps do not drive the dawn light.")
    }
}
