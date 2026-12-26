@testable import PhotoReviewKit
import XCTest

final class ComparisonKeysTests: XCTestCase {
    func testLegendAndBindingsAgreeWithGrid() {
        let expected: [String: ReviewMark] = ["K": .keep, "H": .hold, "D": .discard, "S": .skip]
        for (key, mark) in expected {
            XCTAssertEqual(ReviewDecisionKey.parse(key, hasReviewLater: false)?.mark, mark)
        }
        XCTAssertEqual(ReviewDecisionKey.parse("t", hasReviewLater: true), .later)
        XCTAssertNil(ReviewDecisionKey.parse("t", hasReviewLater: false))
        XCTAssertNil(ReviewDecisionKey.parse("1", hasReviewLater: true))
        XCTAssertEqual(Set(ReviewDecisionKey.legend(hasReviewLater: false).map(\.key)), Set(expected.keys))
    }

    func testSingleOrderSkipsDecisionsAndOnlyLaterWraps() {
        let shots = ["a", "b", "marked", "queued", "e"].map {
            Shot(id: $0, date: nil, kind: .photo, favorite: false, burst: nil, width: 1, height: 1, preview: nil)
        }
        let request = ReviewComparison(singles: shots, selected: shots[1])
        XCTAssertEqual(request.initialIndex, 1)
        XCTAssertTrue(request.steps.allSatisfy { $0.pair().right == nil })
        let ids = request.steps.map { $0.shots[0].id }
        for key in ReviewDecisionKey.allCases {
            XCTAssertEqual(key.next(in: ids, after: 1) { ["marked", "queued"].contains($0) }, 4)
            XCTAssertEqual(key.next(in: ids, after: 4) { _ in false }, key == .later ? 0 : nil)
            XCTAssertNil(key.next(in: ids, after: 1) { _ in true })
        }
    }
}
