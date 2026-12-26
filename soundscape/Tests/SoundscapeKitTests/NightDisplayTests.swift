import XCTest
@testable import SoundscapeKit
@testable import SoundscapeUI

@MainActor
final class NightDisplayTests: XCTestCase {
    func testDimOnlyReplacesWindDownAndSleep() {
        XCTAssertNotNil(NightView.restStatus(dimmed: true, phase: .windDown))
        XCTAssertNotNil(NightView.restStatus(dimmed: true, phase: .asleep))
        XCTAssertNil(NightView.restStatus(dimmed: true, phase: .waking))
        XCTAssertNil(NightView.restStatus(dimmed: true, phase: .morning))
        XCTAssertNil(NightView.restStatus(dimmed: true, phase: .idle))
    }

    func testRevealingControlsDisablesRestDuringSleep() {
        XCTAssertNil(NightView.restStatus(dimmed: false, phase: .windDown))
        XCTAssertNil(NightView.restStatus(dimmed: false, phase: .asleep))
    }
}
