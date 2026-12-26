import XCTest
@testable import SoundscapeKit

/// The main-actor tick loop runs only while it has work.
@MainActor
final class TickLoopTests: XCTestCase {
    func testTheLoopRunsForAnAlarmAndStopsWithIt() {
        let player = SoundscapePlayer.isolated()
        XCTAssertFalse(player.isTickLoopRunning)
        player.scheduleHeadphoneAlarm(minutes: 30)
        XCTAssertTrue(player.isTickLoopRunning)
        player.cancelHeadphoneAlarm()
        XCTAssertFalse(player.isTickLoopRunning)
    }

    func testVisualsNeedAVisibleVisualizer() {
        let player = SoundscapePlayer.isolated()
        XCTAssertFalse(player.visualsWanted, "Playback without a visualizer must not poll at 15 Hz")
        player.beginVisualizing()
        XCTAssertTrue(player.visualsWanted)
        player.visualsActive = false
        XCTAssertFalse(player.visualsWanted)
        player.visualsActive = true
        player.endVisualizing()
        XCTAssertFalse(player.visualsWanted)
    }
}
