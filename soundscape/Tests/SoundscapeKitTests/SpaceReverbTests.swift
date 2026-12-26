@testable import SoundscapeKit
import XCTest

/// The space effect must sound like a room, not an echo: a dense tail that decays on time.
final class SpaceReverbTests: XCTestCase {
    private let rate: Float = 44100

    /// Feeds one click and returns the wet left and right channels.
    private func impulse(space: Float, seconds: Float) -> (left: [Float], right: [Float]) {
        var fx = StereoSpaceFX(sampleRate: rate)
        let count = Int(seconds * rate)
        var left = [Float](repeating: 0, count: count), right = left
        for i in 0..<count {
            let input: Float = i == 0 ? 1 : 0
            let (l, r) = fx.process(left: input, right: input, space: space)
            // Remove the dry click so only the tail remains.
            left[i] = i == 0 ? 0 : l
            right[i] = i == 0 ? 0 : r
        }
        return (left, right)
    }

    private func rms(_ samples: ArraySlice<Float>) -> Float {
        sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1)))
    }

    func testTailDecaysWithinTheReverberationTime() {
        for space: Float in [0.0, 0.5, 1.0] {
            let rt60 = StereoSpaceFX.decaySeconds(space: space)
            let tail = impulse(space: space, seconds: rt60 + 0.4)
            let window = Int(0.05 * rate)
            let early = rms(tail.left[Int(0.05 * rate)..<Int(0.05 * rate) + window])
            let lateStart = Int(rt60 * rate)
            let late = rms(tail.left[lateStart..<lateStart + window])
            XCTAssertGreaterThan(early, 0, "space \(space)")
            // At least 40 dB down by the nominal time; the damping takes off the rest.
            XCTAssertLessThan(late, early * 0.01, "space \(space)")
            XCTAssertTrue(tail.left.allSatisfy(\.isFinite) && tail.right.allSatisfy(\.isFinite))
        }
    }

    func testTailIsDenseNotDiscreteEchoes() {
        let tail = impulse(space: 0.8, seconds: 0.6)
        // In 10 ms windows from 80 ms on, energy spreads over the window instead of one spike.
        let window = Int(0.01 * rate)
        var start = Int(0.08 * rate)
        while start + window <= tail.left.count {
            let slice = tail.left[start..<start + window]
            let peak = slice.map(abs).max() ?? 0
            let level = rms(slice)
            if level > 1e-6 {
                XCTAssertLessThan(peak / level, 6, "an isolated echo at \(Float(start) / rate) s")
            }
            start += window
        }
    }

    func testSidesAreDecorrelated() {
        let tail = impulse(space: 0.7, seconds: 1.0)
        let range = Int(0.05 * rate)..<tail.left.count
        var cross: Float = 0, ll: Float = 0, rr: Float = 0
        for i in range {
            cross += tail.left[i] * tail.right[i]
            ll += tail.left[i] * tail.left[i]
            rr += tail.right[i] * tail.right[i]
        }
        let correlation = abs(cross) / sqrt(ll * rr)
        XCTAssertLessThan(correlation, 0.3)
    }
}
