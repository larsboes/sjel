import Foundation
import XCTest
@testable import PhotoReviewKit

final class TripReviewSourceTests: XCTestCase {
    func testTripSourceKeepsDatesAndCanonicalizesAlbumIDs() throws {
        let dates = DateInterval(start: Date(timeIntervalSince1970: 1_790_000_000), duration: 86_400)
        let source = ReviewSource(dates: dates, albumIDs: ["album-b", "album-a", "album-b"])
        XCTAssertEqual(source.dates, dates)
        XCTAssertEqual(source.albumIDs, ["album-a", "album-b"])
        XCTAssertEqual(try JSONDecoder().decode(ReviewSource.self, from: JSONEncoder().encode(source)), source)
    }
}
