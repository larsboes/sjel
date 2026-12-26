import XCTest
@testable import Sjel

@MainActor
final class NavigationHoldTests: XCTestCase {
    func testALinkOpensAtOnceWithoutAScan() {
        var opened: [String] = []
        NavigationHold().run { opened.append("today") }
        XCTAssertEqual(opened, ["today"])
    }

    func testTheLastLinkWaitsForTheScanToClose() {
        let hold = NavigationHold(), scan = UUID()
        var opened: [String] = []
        hold.begin(scan)
        hold.begin(scan)
        hold.run { opened.append("today") }
        hold.run { opened.append("transit") }
        XCTAssertEqual(opened, [])
        XCTAssertTrue(hold.isWaiting)
        hold.end(scan)
        XCTAssertEqual(opened, ["transit"])
        XCTAssertFalse(hold.isWaiting)
        hold.end(scan)
        XCTAssertEqual(opened, ["transit"])
    }
}
