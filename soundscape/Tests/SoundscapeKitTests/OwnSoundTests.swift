#if os(macOS)
import AVFoundation
import XCTest
@testable import SoundscapeKit

final class OwnSoundTests: XCTestCase {
    // MARK: - Saved data

    func testPresetsFromBeforeOwnSoundsStillLoad() throws {
        let old = """
        [{"bedsideRoom":"warmRain","createdAt":"2026-08-01T20:00:00Z","id":"6F0C6B0E-3E0B-4B57-9E63-0A4C4E1D2F11","mode":"ocean",
          "name":"Shore","params":{"brightness":0.4,"density":0.4,"motion":0.6,"pulse":0,"space":0.8,"warmth":0.7},"detail":"foam"}]
        """
        let file = FileManager.default.temporaryDirectory.appending(path: "own-old-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(old.utf8).write(to: file)
        let preset = try XCTUnwrap(SoundscapePresetStore(fileURL: file).load().first)
        XCTAssertEqual(preset.name, "Shore")
        XCTAssertEqual(preset.detail, .foam)
        XCTAssertNil(preset.own)
    }

    func testUnknownAndDamagedValuesLoadAsSafeOnes() throws {
        func decode(_ json: String) throws -> OwnSound { try JSONDecoder().decode(OwnSound.self, from: Data(json.utf8)) }
        let newer = try decode(#"{"tone":0.4,"pitch":9000,"nature":"volcano","natureLevel":0.9,"noise":4,"look":{"scene":"aurora","speed":-1}}"#)
        XCTAssertEqual(newer.tone, 0.4)
        XCTAssertEqual(newer.pitch, 440)
        XCTAssertEqual(newer.natureLevel, 0, "An unknown place must not sound like rain")
        XCTAssertEqual(newer.noise, 1)
        XCTAssertEqual(newer.pad, 0)
        XCTAssertEqual(newer.look.scene, .original)
        XCTAssertEqual(newer.look.speed, 0)
        XCTAssertEqual(newer.look.density, 0.5)
        XCTAssertTrue(try decode("{}").isSilent)
        let sound = OwnSound(tone: 0.3, pitch: 330, noise: 0.2, noiseColor: .pink, nature: .fire, natureLevel: 0.4,
                             look: MotionLook(scene: .drift, speed: 0.9))
        XCTAssertEqual(try JSONDecoder().decode(OwnSound.self, from: JSONEncoder().encode(sound)), sound)
    }

    @MainActor
    func testPlayerStateFromBeforeScenesStillLoads() throws {
        let suite = "own-state-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        SoundscapePlayer.isolated(defaults: defaults).mode = .ocean
        let key = "soundscape.player.state"
        var state = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(defaults.data(forKey: key))) as? [String: Any])
        for new in ["looks", "own", "ownID"] { state[new] = nil }
        defaults.set(try JSONSerialization.data(withJSONObject: state), forKey: key)
        let player = SoundscapePlayer.isolated(defaults: defaults)
        XCTAssertEqual(player.mode, .ocean)
        XCTAssertFalse(player.isOwnSound)
        XCTAssertEqual(player.look.scene, .original)
    }

    @MainActor
    func testEachSoundKeepsItsOwnScene() throws {
        let suite = "own-look-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testSuite(suite)))
        defer { defaults.removePersistentDomain(forName: testSuite(suite)) }
        let first = SoundscapePlayer.isolated(defaults: defaults)
        first.mode = .rain
        first.look.scene = .drift
        first.look.speed = 0.8
        first.mode = .focus
        XCTAssertEqual(first.look.scene, .original)
        first.startOwnSound()
        first.look.scene = .arcs
        XCTAssertEqual(first.own?.look.scene, .arcs)

        let second = SoundscapePlayer.isolated(defaults: defaults)
        XCTAssertTrue(second.isOwnSound)
        XCTAssertEqual(second.look.scene, .arcs)
        second.mode = .focus
        XCTAssertFalse(second.isOwnSound, "Choosing the mode under an own sound leaves the own sound")
        XCTAssertEqual(second.look.scene, .original)
        second.mode = .rain
        XCTAssertEqual(second.look.scene, .drift)
        XCTAssertEqual(second.look.speed, 0.8)
    }

    @MainActor
    func testSaveChangeRenameDuplicateAndDelete() throws {
        let player = SoundscapePlayer.isolated()
        player.mode = .adaptive
        player.startOwnSound()
        XCTAssertEqual(player.mode, .relax)
        XCTAssertEqual(player.soundTitle, "New sound")
        XCTAssertTrue(player.ownHasChanges)
        player.own?.pitch = 330
        player.saveCurrentPreset(name: " Evening ")
        XCTAssertEqual(player.soundTitle, "Evening")
        XCTAssertFalse(player.ownHasChanges)

        player.own?.noise = 0.5
        XCTAssertTrue(player.ownHasChanges)
        XCTAssertEqual(player.ownSounds.first?.own?.noise, 0, "A change is not written before the owner saves it")
        player.saveOwnChanges()
        XCTAssertEqual(player.ownSounds.first?.own?.noise, 0.5)
        XCTAssertFalse(player.ownHasChanges)

        player.own?.tone = 0.1
        player.look.scene = .drift
        XCTAssertEqual(player.ownSounds.first?.own?.look.scene, .drift, "The scene is saved at once")
        XCTAssertNotEqual(player.ownSounds.first?.own?.tone, 0.1, "The parts are not")
        player.own?.tone = try XCTUnwrap(player.ownSounds.first?.own?.tone)
        XCTAssertFalse(player.ownHasChanges)

        let evening = try XCTUnwrap(player.ownSounds.first)
        player.duplicatePreset(evening)
        XCTAssertEqual(player.ownSounds.map(\.name), ["Evening", "Evening copy"])
        XCTAssertNotEqual(player.ownSounds[0].id, player.ownSounds[1].id)
        player.renamePreset(player.ownSounds[1], to: "Late")
        player.renamePreset(player.ownSounds[1], to: "  ")
        XCTAssertEqual(player.ownSounds.map(\.name), ["Evening", "Late"])

        player.deletePreset(evening)
        XCTAssertEqual(player.ownSounds.map(\.name), ["Late"])
        XCTAssertTrue(player.isOwnSound, "Deleting the saved form does not stop the sound that plays")
        XCTAssertTrue(player.ownHasChanges)
        XCTAssertEqual(player.own?.noise, 0.5)
    }

    @MainActor
    func testLeavingUnsavedPartsOffersAnUndo() throws {
        let player = SoundscapePlayer.isolated()
        player.mode = .focus
        player.startOwnSound()
        player.own?.rhythm = 0.7
        player.mode = .focus
        XCTAssertFalse(player.isOwnSound)
        XCTAssertNotNil(player.discardedMix)
        player.restoreDiscardedMix()
        XCTAssertEqual(player.own?.rhythm, 0.7)
        player.saveCurrentPreset(name: "Beat")
        player.mode = .ocean
        XCTAssertNil(player.discardedMix, "A saved sound needs no undo")
        player.applyPreset(try XCTUnwrap(player.ownSounds.first))
        XCTAssertEqual(player.mode, .focus)
        XCTAssertEqual(player.soundTitle, "Beat")
        XCTAssertFalse(player.isPlaying)
    }

    // MARK: - Slow curves

    func testPadOpensSlowlyAndStaysInTuneWithTheTone() {
        let sound = OwnSound(warmth: 0.2, opening: 5)
        XCTAssertEqual(OwnVoice.openness(seconds: 0, sound: sound), 0)
        XCTAssertEqual(OwnVoice.openness(seconds: 300, sound: sound), 0.8, accuracy: 1e-9)
        XCTAssertEqual(OwnVoice.openness(seconds: 9000, sound: sound), 0.8, accuracy: 1e-9)
        let steps = (0...300).map { OwnVoice.openness(seconds: Double($0), sound: sound) }
        XCTAssertTrue(zip(steps, steps.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 0.005 })
        XCTAssertEqual(OwnVoice.padEntrance(seconds: 2, hasTone: true), 0, "The tone starts alone")
        XCTAssertEqual(OwnVoice.padEntrance(seconds: 15, hasTone: true), 1)
        for semitone in 0...24 {
            let pitch = 110 * pow(2, Double(semitone) / 12)
            let root = OwnVoice.padRoot(pitch: pitch)
            XCTAssertTrue((130..<260).contains(root))
            let octaves = log2(pitch / root)
            XCTAssertEqual(octaves, octaves.rounded(), accuracy: 1e-9)
        }
    }

    // MARK: - Rendering

    private struct Take {
        var left: [Float] = []
        var right: [Float] = []

        /// The largest jump between two neighbouring samples from `start` on.
        func largestStep(from start: Int = 0) -> Float {
            [left, right].map { side in zip(side[start...], side[(start + 1)...]).reduce(Float(0)) { max($0, abs($1.1 - $1.0)) } }.max()!
        }

        func rms(_ range: Range<Int>) -> Double {
            (left[range].reduce(0.0) { $0 + Double($1 * $1) } / Double(range.count)).squareRoot()
        }
    }

    private func render(_ kernel: SoundscapeKernel, seconds: Double, into take: inout Take) {
        let block = 512
        var l = [Float](repeating: 0, count: block), r = l
        for _ in 0..<Int(seconds * Double(kernel.sampleRate) / Double(block)) {
            kernel.render(left: &l, right: &r, frameCount: block)
            take.left += l
            take.right += r
        }
    }

    func testEverySampleIsFiniteAndBelowFullScale() {
        for (name, sound) in Self.samples {
            for speaker in [false, true] {
                let kernel = SoundscapeKernel(sampleRate: 22050)
                var state = Self.control(sound)
                state.speakerVoicing = speaker
                state.volume = 1
                kernel.updateControl(state)
                var take = Take()
                render(kernel, seconds: 20, into: &take)
                XCTAssertTrue((take.left + take.right).allSatisfy { $0.isFinite && abs($0) < 0.9 }, name)
                XCTAssertGreaterThan(take.rms(take.left.count / 2..<take.left.count), 0.002, name)
            }
        }
    }

    func testLevelsPitchAndSwitchesNeverClick() {
        let rate: Float = 44100
        let kernel = SoundscapeKernel(sampleRate: rate)
        var take = Take()
        // Two pure parts, where a click cannot hide.
        var state = Self.control(OwnSound(tone: 1, pitch: 440, pad: 1, warmth: 0, opening: 0))
        kernel.updateControl(state)
        render(kernel, seconds: 16, into: &take)
        let steady = take.largestStep(from: take.left.count / 2)
        let changed = take.left.count
        for sound in [OwnSound(tone: 0, pad: 1, warmth: 0, opening: 0), OwnSound(tone: 1, pitch: 110, pad: 0),
                      OwnSound(tone: 1, pitch: 440, pad: 1, warmth: 1, opening: 0), OwnSound(tone: 1, pitch: 440, pad: 1, warmth: 0, opening: 0)] {
            state.own = sound
            kernel.updateControl(state)
            render(kernel, seconds: 1.5, into: &take)
        }
        XCTAssertLessThan(take.largestStep(from: changed), steady * 1.35)
        // Into a mode and back. Meditate has almost no noise that could hide a click.
        for own in [nil, OwnSound(tone: 1, pitch: 440, pad: 1, warmth: 0, opening: 0)] {
            state.own = own
            state.mode = .meditate
            state.effectiveMode = .meditate
            kernel.updateControl(state)
            render(kernel, seconds: 2, into: &take)
        }
        XCTAssertLessThan(take.largestStep(from: changed), steady * 1.35)
    }

    func testThePadGetsBrighterWhileTheLevelStays() {
        let rate = 12000
        let kernel = SoundscapeKernel(sampleRate: Float(rate))
        kernel.updateControl(Self.control(OwnSound(tone: 0, pad: 1, warmth: 0, opening: 2)))
        var take = Take()
        render(kernel, seconds: 150, into: &take)
        /// The part of the level above about 700 Hz.
        func bright(_ range: Range<Int>) -> Double {
            var low = (0.0, 0.0), high = 0.0
            let k = 1 - exp(-2 * Double.pi * 700 / Double(rate))
            for sample in take.left[range] {
                low.0 += k * (Double(sample) - low.0)
                let once = Double(sample) - low.0
                low.1 += k * (once - low.1)
                high += (once - low.1) * (once - low.1)
            }
            return (high / Double(range.count)).squareRoot() / take.rms(range)
        }
        let early = 5 * rate..<25 * rate, middle = 55 * rate..<75 * rate, late = 125 * rate..<145 * rate
        XCTAssertGreaterThan(bright(middle), bright(early) * 1.15)
        XCTAssertGreaterThan(bright(late), bright(middle) * 1.05)
        XCTAssertEqual(20 * log10(take.rms(late) / take.rms(early)), 0, accuracy: 2.5)
    }

    func testOwnSoundsStayNearTheLevelOfTheModes() {
        func level(_ state: KernelControlState) -> Double {
            let kernel = SoundscapeKernel(sampleRate: 22050)
            kernel.updateControl(state)
            var take = Take()
            render(kernel, seconds: 40, into: &take)
            return 20 * log10(take.rms(take.left.count / 2..<take.left.count))
        }
        let modes = [SoundscapeMode.focus, .relax, .brownNoise, .rain, .ocean].map {
            level(KernelControlState(mode: $0, params: $0.defaultParams, isPlaying: true, analysisEnabled: false))
        }
        for (name, sound) in Self.samples {
            XCTAssertLessThan(level(Self.control(sound)), modes.max()! + 2, name)
        }
        XCTAssertGreaterThan(level(Self.control(OwnSound())), modes.min()! - 3)
    }

    func testTheAlarmPlaysOverAnOwnSoundAndTheBreathingBellRings() {
        func peak(_ change: (inout KernelControlState) -> Void) -> Double {
            let kernel = SoundscapeKernel(sampleRate: 22050)
            var state = Self.control(OwnSound(tone: 0, pad: 0))
            kernel.updateControl(state)
            var take = Take()
            render(kernel, seconds: 1, into: &take)
            XCTAssertLessThan(take.rms(0..<take.left.count), 0.0005, "All parts off is silent")
            let start = take.left.count
            change(&state)
            kernel.updateControl(state)
            render(kernel, seconds: 3, into: &take)
            return take.rms(start..<take.left.count)
        }
        XCTAssertGreaterThan(peak { $0.wakeChimeActive = true }, 0.02)
        XCTAssertGreaterThan(peak { $0.meditationBellTrigger = 1 }, 0.005)
    }

    func testAMoveToAnotherDeviceContinuesTheOpening() {
        let sound = OwnSound(tone: 0, pad: 1, warmth: 0, opening: 1)
        var state = Self.control(sound)
        state.start = MusicPosition(seconds: 600)
        state.revision = 1
        let kernel = SoundscapeKernel(sampleRate: 12000)
        kernel.updateControl(state)
        var take = Take()
        render(kernel, seconds: 2, into: &take)
        // At minute ten the pad has long entered. A restart would still be silent in the first half second.
        XCTAssertGreaterThan(take.rms(6000..<12000), 0.01)
        XCTAssertGreaterThan(kernel.position.seconds, 601)
    }

    // MARK: - Listening

    /// Loudness of the own sounds beside the modes they must fit in with. Measure the files with ebur128.
    func testRenderLoudnessComparison() throws {
        guard let path = ProcessInfo.processInfo.environment["SJEL_LISTEN_DIR"] else {
            throw XCTSkip("Set SJEL_LISTEN_DIR to render the own sounds.")
        }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for mode in [SoundscapeMode.focus, .relax, .brownNoise, .rain, .ocean, .fireplace, .energize, .meditate] {
            try write(KernelControlState(mode: mode, params: mode.defaultParams, isPlaying: true, analysisEnabled: false),
                      seconds: 60, to: dir.appending(path: "mode-\(mode.rawValue).wav"))
        }
        for (name, sound) in Self.samples {
            try write(Self.control(sound), seconds: 60, to: dir.appending(path: "own-\(name).wav"))
        }
    }

    private func write(_ control: KernelControlState, seconds: Int, to url: URL) throws {
        let rate = 44100, block = 1024
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block)))
        let channels = try XCTUnwrap(buffer.floatChannelData)
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let kernel = SoundscapeKernel(sampleRate: Float(rate))
        kernel.updateControl(control)
        var working = Duration.zero
        for start in stride(from: 0, to: seconds * rate, by: block) {
            let count = min(block, seconds * rate - start)
            buffer.frameLength = AVAudioFrameCount(count)
            working += ContinuousClock().measure { kernel.render(left: channels[0], right: channels[1], frameCount: count) }
            try file.write(from: buffer)
        }
        print(String(format: "render %@ %.2f %% of one core", url.lastPathComponent, working / .seconds(seconds) * 100))
    }

    private static func control(_ sound: OwnSound, mode: SoundscapeMode = .relax) -> KernelControlState {
        var state = KernelControlState(mode: mode, params: mode.defaultParams, isPlaying: true, analysisEnabled: false)
        state.own = sound
        return state
    }

    private static let samples: [(String, OwnSound)] = [
        ("start", OwnSound()),
        // The whole idea in one minute: a pure tone, then a pad that gets brighter.
        ("opening", OwnSound(warmth: 0, opening: 1)),
        ("tone", OwnSound(tone: 1, pad: 0)),
        ("pad-open", OwnSound(tone: 0, pad: 1, warmth: 0, opening: 0)),
        ("pad-warm", OwnSound(tone: 0, pad: 1, warmth: 1, opening: 0)),
        ("brown", OwnSound(tone: 0, pad: 0, noise: 1)),
        ("pink", OwnSound(tone: 0, pad: 0, noise: 1, noiseColor: .pink)),
        ("speech", OwnSound(tone: 0, pad: 0, noise: 1, noiseColor: .speechMask)),
        ("rain", OwnSound(tone: 0, pad: 0, nature: .rain, natureLevel: 1)),
        ("ocean", OwnSound(tone: 0, pad: 0, nature: .ocean, natureLevel: 1)),
        ("forest", OwnSound(tone: 0, pad: 0, nature: .forest, natureLevel: 1)),
        ("fire", OwnSound(tone: 0, pad: 0, nature: .fire, natureLevel: 1)),
        ("rhythm", OwnSound(tone: 0, pad: 0, rhythm: 1)),
        ("everything", OwnSound(tone: 1, pad: 1, warmth: 0, opening: 0, noise: 1, natureLevel: 1, rhythm: 1)),
    ]
}
#endif
