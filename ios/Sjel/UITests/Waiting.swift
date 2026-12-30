import XCTest

/// `waitForExistence` looks for the first time after one second, also when the element is already there. These look at once.
/// The limits stay the same, so a slow page fails as before.
extension XCUIElement {
    func appears(within seconds: TimeInterval) -> Bool { Self.poll(seconds) { self.exists } }
    func disappears(within seconds: TimeInterval) -> Bool { Self.poll(seconds) { !self.exists } }

    private static func poll(_ seconds: TimeInterval, _ isDone: () -> Bool) -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        repeat {
            if isDone() { return true }
            RunLoop.current.run(until: .now.addingTimeInterval(0.1))
        } while Date.now < end
        return isDone()
    }
}

extension XCTestCase {
    /// Keeps a picture of the screen in the result. An animation ends first.
    @MainActor func capture(_ name: String) {
        RunLoop.current.run(until: .now.addingTimeInterval(0.5))
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }
}

extension XCUIApplication {
    /// Scrolls until the row is between the glass bars. A row behind one of them counts as hittable, but the bar takes the tap.
    @MainActor func reach(_ row: XCUIElement) {
        let top = navigationBars.firstMatch.frame.maxY, bottom = tabBars.firstMatch.frame.minY
        for _ in 0..<8 {
            if row.frame.midY < top { swipeDown(velocity: .slow) } else if row.frame.midY > bottom { swipeUp(velocity: .slow) } else { return }
        }
    }
}
