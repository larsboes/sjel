import UIKit
import XCTest
@testable import Sjel

@MainActor
final class BackgroundTimeTests: XCTestCase {
    func testItEndsOnceWhenIOSTakesTheTimeBack() throws {
        var expire: (@MainActor @Sendable () -> Void)?
        var ended: [UIBackgroundTaskIdentifier] = []
        let task = UIBackgroundTaskIdentifier(rawValue: 7)
        let time = BackgroundTime("Test", begin: { expire = $1; return task }, finish: { ended.append($0) })
        XCTAssertTrue(ended.isEmpty)
        try XCTUnwrap(expire)()
        time.end()
        XCTAssertEqual(ended, [task])
    }

    func testItDoesNotEndATaskThatIOSRefused() {
        var ended = 0
        BackgroundTime("Test", begin: { _, _ in .invalid }, finish: { _ in ended += 1 }).end()
        XCTAssertEqual(ended, 0)
    }
}
