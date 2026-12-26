import Foundation
import SleepCore
import XCTest

final class WristArmStatusTests: XCTestCase {
    func testOnlyArmedStatusForTheCurrentPlanConfirms() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let plan = WakePlan(onset: now, cycleMinutes: 90,
                            windowStart: now.addingTimeInterval(27_000),
                            windowEnd: now.addingTimeInterval(28_800))
        let night = WristNight(plan: plan, allowEarly: true)
        let id = try XCTUnwrap(night.planID)
        let status = WristArmStatus(planID: id, armed: true)
        let received = try XCTUnwrap(WristArmStatus.decode(status.encoded()))

        XCTAssertTrue(received.confirms(WristNight.decode(night.encoded())))
        XCTAssertFalse(received.confirms(WristNight(plan: plan, allowEarly: true)))
        XCTAssertFalse(received.confirms(nil))
        XCTAssertFalse(WristArmStatus(planID: id, armed: false).confirms(night))
    }

    func testLegacyPlanStillDecodesButCannotBeConfirmed() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let plan = WakePlan(onset: now, cycleMinutes: 90, windowStart: now, windowEnd: now)
        let legacy = WristNight(plan: plan, allowEarly: false, planID: nil)
        let decoded = try XCTUnwrap(WristNight.decode(legacy.encoded()))
        XCTAssertNil(decoded.planID)
        XCTAssertEqual(decoded.plan, plan)
        XCTAssertFalse(WristArmStatus(planID: UUID(), armed: true).confirms(decoded))
    }
}
