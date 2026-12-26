import XCTest
@testable import SoundscapeKit

@MainActor
final class NightVolumeTests: XCTestCase {
    /// Regression: during the 20-minute wind-down the night volume slider used to be weighted by
    /// the fade, so turning it down just after Start Night barely lowered the sound.
    func testNightVolumeSliderIsHeardAtOnceDuringWindDown() {
        let suiteName = "night-volume-\(UUID())"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }
        let logURL = FileManager.default.temporaryDirectory.appending(path: "night-volume-\(UUID()).json")
        let controller = SleepCycleController(logStore: NightLogStore(fileURL: logURL), defaults: defaults)
        let player = SoundscapePlayer.isolated()
        let start = Date(timeIntervalSince1970: 1_764_000_000)

        controller.startNight(player: player, now: start)
        controller.tick(player: player, now: start.addingTimeInterval(60))
        XCTAssertGreaterThan(player.levelMultiplier, 0.9, "One minute in, the wind-down has barely started")

        controller.nightLevel = 0.1
        XCTAssertEqual(player.levelMultiplier, 0.1, accuracy: 0.0001, "The slider applies without waiting for a tick")
        controller.tick(player: player, now: start.addingTimeInterval(120))
        XCTAssertEqual(player.levelMultiplier, 0.1, accuracy: 0.0001, "The fade must not pull it back up")
        controller.stop(player: player, now: start.addingTimeInterval(180))

        controller.startNight(player: player, now: start.addingTimeInterval(3600))
        controller.tick(player: player, now: start.addingTimeInterval(3660))
        XCTAssertGreaterThan(player.levelMultiplier, 0.9, "A new night starts with the normal wind-down again")
        controller.stop(player: player, now: start.addingTimeInterval(3700))
    }
}
