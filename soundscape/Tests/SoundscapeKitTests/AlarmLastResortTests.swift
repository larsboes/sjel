import XCTest
@testable import SoundscapeKit

final class AlarmLastResortTests: XCTestCase {
    func testTemporalThreeTiming() {
        let sr = 1000
        let on = (0..<(4 * sr)).filter { SoundscapeKernel.temporalThreeIsOn(sample: $0, samplesPerSecond: sr) }
        XCTAssertEqual(on.count, 3 * sr / 2, "Three 0.5 s tones per 4 s cycle")
        for start in [0, 1000, 2000] {
            XCTAssertTrue(SoundscapeKernel.temporalThreeIsOn(sample: start, samplesPerSecond: sr))
            XCTAssertFalse(SoundscapeKernel.temporalThreeIsOn(sample: start + 500, samplesPerSecond: sr))
        }
        XCTAssertFalse(SoundscapeKernel.temporalThreeIsOn(sample: 3200, samplesPerSecond: sr), "1.5 s pause")
        XCTAssertTrue(SoundscapeKernel.temporalThreeIsOn(sample: 4000, samplesPerSecond: sr), "Repeats every 4 s")
    }

    /// 520 Hz energy in a tone window against the pause after it, from a fresh alarm at `level`.
    private func toneToPauseRatio(level: Float) -> Double {
        let sr = 44100
        let kernel = SoundscapeKernel(sampleRate: Float(sr))
        kernel.updateControl(KernelControlState(mode: .sleep, volume: 0.8, isPlaying: true,
                                                wakeChimeActive: true, alarmLevel: level))
        var left = [Float](repeating: 0, count: 4 * sr), right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                var offset = 0
                while offset < 4 * sr {
                    let n = min(512, 4 * sr - offset)
                    kernel.render(left: l.baseAddress! + offset, right: r.baseAddress! + offset, frameCount: n)
                    offset += n
                }
            }
        }
        func energy(_ range: Range<Int>) -> Double {
            // Goertzel power at 520 Hz.
            let coeff = 2 * cos(2 * Double.pi * 520 / Double(sr))
            var s1 = 0.0, s2 = 0.0
            for i in range {
                let s = Double(left[i]) + coeff * s1 - s2
                s2 = s1
                s1 = s
            }
            return s1 * s1 + s2 * s2 - coeff * s1 * s2
        }
        // Second tone (1.1–1.4 s) against the long pause (3.1–3.4 s).
        let tone = energy(Int(1.1 * Double(sr))..<Int(1.4 * Double(sr)))
        let pause = energy(Int(3.1 * Double(sr))..<Int(3.4 * Double(sr)))
        return tone / max(pause, 1e-9)
    }

    func testLastResortToneFollowsTemporalThreeAtTopLevel() {
        XCTAssertGreaterThan(toneToPauseRatio(level: 1.0), 20, "520 Hz should pulse in the temporal-3 pattern")
    }

    func testMelodicStageHasNoLastResortTone() {
        XCTAssertLessThan(toneToPauseRatio(level: 0.3), 5, "Below the threshold the chime stays melodic only")
    }
}
