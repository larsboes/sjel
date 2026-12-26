#if os(macOS)
import AVFoundation
import XCTest
@testable import SoundscapeKit

final class ObservatoryListeningTests: XCTestCase {
    func testMotifThinsAndReturns() {
        var room = CoastalScore(rate: 8000)
        var counts = [Int]()
        for (index, progress) in [0.05, 0.5, 0.88].enumerated() {
            let before = room.noteCount
            for i in 0..<80000 {
                let frame = index * 80000 + i
                let (l, r) = room.sample(frame: frame, mode: .focus, mix: .init(), progress: progress, pulse: 0.34)
                guard abs(l) < 1 && abs(r) < 1 else { return XCTFail("Invalid sample at \(frame)") }
            }
            counts.append(room.noteCount - before)
        }
        XCTAssertGreaterThan(counts[0], counts[1])
        XCTAssertGreaterThan(counts[2], counts[1])
        XCTAssertGreaterThan(room.dropCount, 0)
    }

    func testRenderComparison() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["SJEL_LISTEN_DIR"] else { throw XCTSkip("Set SJEL_LISTEN_DIR to render the listening pair.") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rate = 44100
        let seconds = 25 * 60
        let total = seconds * rate
        let block = 1024
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block)))
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for name in ["Focus", "Observatory"] {
            let baseline = SoundscapeKernel(sampleRate: Float(rate))
            var control = KernelControlState(mode: .focus, isPlaying: true, analysisEnabled: false)
            if name == "Observatory" { control.coast = CoastalMix() }
            let file = try AVAudioFile(forWriting: dir.appendingPathComponent(name + ".wav"), settings: format.settings)
            var peak: Float = 0
            for start in stride(from: 0, to: total, by: block) {
                let count = min(block, total - start)
                let time = Double(start) / Double(rate)
                let session = SoundscapeSession(durationSeconds: Double(seconds), elapsedSeconds: time)
                control.arcEnvelope = Float(session.arcEnvelope(for: .focus))
                control.progress = session.progress
                baseline.updateControl(control)
                buffer.frameLength = AVAudioFrameCount(count)
                baseline.render(left: channels[0], right: channels[1], frameCount: count)
                for i in 0..<count {
                    peak = max(peak, abs(channels[0][i]), abs(channels[1][i]))
                }
                try file.write(from: buffer)
            }
            XCTAssertEqual(file.length, Int64(total))
            XCTAssertTrue(peak > 0 && peak < 1)
            print("\(name): \(file.length) frames, peak \(peak), keys \(baseline.coastalCounts.notes), drops \(baseline.coastalCounts.drops)")
        }
    }
}
#endif
