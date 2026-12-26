#if os(macOS)
import AVFoundation
import XCTest
@testable import SoundscapeKit

/// Both sides run the shipping renderer. No test-only overdubs.
private enum Trial: String, CaseIterable {
    case bowls = "Bowls"
    case speaker = "Bowls-speaker"
    case study = "Study"
    case train = "Night-Train"
    case warmRain = "Warm-Rain"
    case warmSpeaker = "Warm-Rain-speaker"
    case rain, ocean, forest, fireplace

    func control(rich: Bool) -> KernelControlState {
        let night: BedsideRoom? = switch self {
        case .bowls, .speaker: rich ? .resonantBowls : .crystalBowls
        case .train: rich ? .woodenTrain : .nightTrain
        case .warmRain, .warmSpeaker: rich ? .rainOnGlass : .warmRain
        default: nil
        }
        let mode = night != nil ? SoundscapeMode.bedside : (self == .study ? .study : SoundscapeMode(rawValue: rawValue)!)
        var control = KernelControlState(mode: mode, bedsideRoom: night ?? .warmRain, params: mode.defaultParams,
                                         isPlaying: true, speakerVoicing: self == .speaker || self == .warmSpeaker,
                                         analysisEnabled: false)
        if rich {
            if mode == .study { control.coast = CoastalMix() }
            control.layerMix.detail = NatureDetail(mode: mode)
        }
        return control
    }
}

final class InstrumentListeningTests: XCTestCase {
    func testResonanceRingsAfterExcitationAndDecays() {
        let rate = 12000
        var resonance = BowlResonance(frequency: 220.16, rate: Double(rate))
        var peaks = [Float](repeating: 0, count: 10)
        for frame in 0..<(rate * peaks.count) {
            let input = frame < rate ? Float(sin(2 * .pi * 220 * Double(frame) / Double(rate))) : 0
            let level = abs(resonance.sample(input))
            peaks[frame / rate] = max(peaks[frame / rate], level)
        }
        XCTAssertGreaterThan(peaks[1], 0.1)
        XCTAssertLessThan(peaks[9], peaks[1] * 0.3)
    }

    func testInstrumentPairs() throws {
        let directory = ProcessInfo.processInfo.environment["SJEL_LISTEN_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let directory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let rate = directory == nil ? 12000 : 44100
        let seconds = directory == nil ? 4 : 60
        let block = 1024
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block)))
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for trial in Trial.allCases {
            let kernel = SoundscapeKernel(sampleRate: Float(rate))
            let richer = SoundscapeKernel(sampleRate: Float(rate))
            kernel.updateControl(trial.control(rich: false))
            richer.updateControl(trial.control(rich: true))
            var left = [Float](repeating: 0, count: block), right = left
            func output(_ suffix: String) throws -> AVAudioFile? {
                guard let directory else { return nil }
                let url = directory.appendingPathComponent("\(trial.rawValue)-\(suffix).wav")
                var settings = format.settings
                settings[AVLinearPCMIsNonInterleaved] = false
                return try AVAudioFile(forWriting: url, settings: settings)
            }
            let current = try output("current")
            let candidate = try output("trial")
            var difference = 0.0
            var peak: Float = 0
            let total = rate * seconds
            for start in stride(from: 0, to: total, by: block) {
                let count = min(block, total - start)
                buffer.frameLength = AVAudioFrameCount(count)
                kernel.render(left: channels[0], right: channels[1], frameCount: count)
                try current?.write(from: buffer)
                richer.render(left: &left, right: &right, frameCount: count)
                for i in 0..<count {
                    let l = left[i] - channels[0][i], r = right[i] - channels[1][i]
                    difference += Double(l * l + r * r)
                    channels[0][i] = left[i]
                    channels[1][i] = right[i]
                    peak = max(peak, abs(channels[0][i]), abs(channels[1][i]))
                }
                try candidate?.write(from: buffer)
            }
            let delta = sqrt(difference / Double(2 * total))
            XCTAssertGreaterThan(delta, 0.0001, trial.rawValue)
            XCTAssertLessThan(peak, 1, trial.rawValue)
            if let current, let candidate {
                XCTAssertEqual(current.length, Int64(total))
                XCTAssertEqual(candidate.length, current.length)
                print("\(trial.rawValue): \(total) frames, difference RMS \(delta), peak \(peak)")
            }
        }
    }
}
#endif
