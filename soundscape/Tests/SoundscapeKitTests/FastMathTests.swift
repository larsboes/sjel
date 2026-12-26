import XCTest
@testable import SoundscapeKit

/// The renderer replaces the library `sin` and `tanh`. These bounds keep the difference inaudible.
final class FastMathTests: XCTestCase {
    func testSineMatchesTheLibrary() {
        var worst = 0.0
        for i in 0..<100_000 {
            let turns = Double(i) / 100_000
            let exact = sin(turns * 2 * .pi)
            worst = max(worst, abs(Double(sine(turns: turns)) - exact),
                        abs(Double(sine(turns: SIMD4(repeating: turns))[3]) - exact))
        }
        XCTAssertLessThan(worst, 4e-7)
    }

    func testSoftClipMatchesTanhAndNeverExceedsFullScale() {
        var quiet = 0.0, loud = 0.0
        for i in -100_000...100_000 {
            let x = Float(i) / 10_000
            let y = softClip(SIMD2(x, -x))
            XCTAssertEqual(y[0], -y[1])
            let error = abs(Double(y[0]) - tanh(Double(x)))
            loud = max(loud, error)
            if abs(x) <= 2 { quiet = max(quiet, error) }
        }
        XCTAssertLessThan(quiet, 3e-7)
        XCTAssertLessThan(loud, 1.1e-4)
        XCTAssertLessThanOrEqual(softClip(SIMD2(repeating: 1e9))[0], 1)
    }
}
