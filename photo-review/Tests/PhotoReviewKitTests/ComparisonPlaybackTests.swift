@testable import PhotoReviewKit
import XCTest

final class ComparisonPlaybackTests: XCTestCase {
    func testCommonTimelineClampsAndCorrectsDrift() throws {
        XCTAssertNil(VideoTimeline(left: .nan, right: 4))
        XCTAssertNil(VideoTimeline(left: 2, right: 0))
        let timeline = try XCTUnwrap(VideoTimeline(left: 5, right: 4.5))
        XCTAssertEqual(timeline.position(-1), 0)
        XCTAssertEqual(timeline.position(10), 4.5)
        XCTAssertEqual(timeline.correction(left: 1, right: 1.01), .none)
        XCTAssertEqual(timeline.correction(left: 1, right: 1.3), .align(1))
        XCTAssertEqual(timeline.correction(left: 4.49, right: 4.5), .stop)
    }
}
