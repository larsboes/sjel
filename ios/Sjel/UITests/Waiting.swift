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
