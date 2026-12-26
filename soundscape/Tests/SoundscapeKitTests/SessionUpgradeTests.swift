import XCTest
@testable import SoundscapeKit
@testable import SoundscapeUI

final class SessionUpgradeTests: XCTestCase {
    private func render(_ kernel: SoundscapeKernel, frames: Int) -> [Float] {
        var left = [Float](repeating: 0, count: frames)
        var right = left
        kernel.render(left: &left, right: &right, frameCount: frames)
        XCTAssertTrue(zip(left, right).allSatisfy { abs($0) < 1 && abs($1) < 1 })
        return left
    }

    /// Whole sessions without writing samples to disk or opening an audio output.
    func testATimedSessionChangesOncePerSecondAndLosesNoTime() {
        var session = SoundscapeSession(durationSeconds: 10)
        var pending: TimeInterval = 0, changes = 0, ticks = 0
        while !session.isFinished {
            pending += 0.066
            ticks += 1
            if session.showsChange(after: pending) {
                session.elapsedSeconds += pending
                pending = 0
                changes += 1
            }
        }
        XCTAssertEqual(changes, 10)
        XCTAssertEqual(ticks, 152)
        XCTAssertEqual(session.elapsedSeconds, 152 * 0.066, accuracy: 0.0001)
    }

    func testFullSessionsAndNightRenderCost() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SJEL_FULL_SESSIONS"] == "1",
                          "Run the long listening checks in Release.")
        let rate = 44100
        let block = 1024
        var left = [Float](repeating: 0, count: block), right = left
        func run(_ mode: SoundscapeMode, minutes: Int, analysis: Bool) {
            let kernel = SoundscapeKernel(sampleRate: Float(rate))
            let total = minutes * 60 * rate
            var state = KernelControlState(mode: mode, params: mode.defaultParams, isPlaying: true,
                                           analysisEnabled: analysis)
            if mode.supportsCoast { state.coast = CoastalMix() }
            var prevL: Float = 0, prevR: Float = 0, peak: Float = 0, maxStep: Float = 0
            let start = ContinuousClock.now
            for offset in stride(from: 0, to: total, by: block) {
                let session = SoundscapeSession(durationSeconds: Double(minutes * 60),
                                               elapsedSeconds: Double(offset) / Double(rate))
                state.progress = session.progress
                state.arcEnvelope = Float(session.arcEnvelope(for: mode))
                kernel.updateControl(state)
                let count = min(block, total - offset)
                kernel.render(left: &left, right: &right, frameCount: count)
                for i in 0..<count {
                    let l = left[i], r = right[i]
                    guard l.isFinite && r.isFinite else { return XCTFail("Nonfinite sample at \(offset + i)") }
                    maxStep = max(maxStep, abs(l - prevL), abs(r - prevR))
                    peak = max(peak, abs(l), abs(r))
                    prevL = l
                    prevR = r
                }
            }
            print("render \(mode) \(minutes)m analysis=\(analysis) \(total) frames peak=\(peak) step=\(maxStep) time=\(start.duration(to: .now))")
            XCTAssertEqual(kernel.position.seconds, Double(minutes * 60), accuracy: 1.0 / Double(rate))
            XCTAssertGreaterThan(peak, 0)
            XCTAssertLessThan(peak, 1)
            XCTAssertLessThan(maxStep, 0.12)
            XCTAssertEqual(kernel.visualSnapshot().rms > 0, analysis)
            if mode.supportsCoast {
                XCTAssertGreaterThan(kernel.coastalCounts.notes, 0)
                XCTAssertGreaterThan(kernel.coastalCounts.drops, 0)
                XCTAssertLessThan(max(abs(prevL), abs(prevR)), 0.001)
            }
        }
        for analysis in [true, false, true, false] { run(.bedside, minutes: 1, analysis: analysis) }
        for minutes in [25, 50, 90] {
            for mode in [SoundscapeMode.focus, .study] { run(mode, minutes: minutes, analysis: false) }
        }
    }

    func testSessionArcsAtEachDurationAndAfterDisplaySleeps() {
        for mode in [SoundscapeMode.focus, .study] {
            for minutes in [25, 50, 90] {
                let duration = Double(minutes * 60)
                let kernel = SoundscapeKernel(sampleRate: 8000)
                var state = KernelControlState(mode: mode, params: mode.defaultParams, isPlaying: true, analysisEnabled: false)
                state.coast = CoastalMix()
                var notes: [Int] = []
                for progress in [0.05, 0.5, 0.88, 0.98] {
                    let before = kernel.coastalCounts.notes
                    let cursor = duration * progress
                    state.progress = progress
                    state.revision += 1
                    state.start.seconds = cursor
                    kernel.updateControl(state)
                    let audio = render(kernel, frames: 8000 * 24)
                    XCTAssertNotEqual(audio.max(), 0)
                    XCTAssertEqual(kernel.position.seconds, cursor + 24, accuracy: 0.001)
                    notes.append(kernel.coastalCounts.notes - before)
                }
                XCTAssertGreaterThan(notes[0], notes[1], "\(mode) \(minutes) \(notes)")
                XCTAssertGreaterThan(notes[2], notes[1])
                XCTAssertEqual(notes[3], 0)
            }
        }
    }

    func testNatureDetailRoundTripAndIsolation() throws {
        var mix = try JSONDecoder().decode(SoundscapeLayerMix.self, from: Data("{}".utf8))
        XCTAssertNil(mix.detail)
        mix.detail = .foam
        let restored = try JSONDecoder().decode(SoundscapeLayerMix.self, from: JSONEncoder().encode(mix))
        XCTAssertEqual(restored.detail, .foam)
        for mode in [SoundscapeMode.forest, .ocean, .focus] {
            let plain = SoundscapeKernel(sampleRate: 12000)
            let detailed = SoundscapeKernel(sampleRate: 12000)
            var control = KernelControlState(mode: mode, isPlaying: true)
            plain.updateControl(control)
            control.layerMix = restored
            detailed.updateControl(control)
            let same = render(plain, frames: 12000) == render(detailed, frames: 12000)
            XCTAssertEqual(same, mode != .ocean)
        }
    }

    func testWindowAndIndependentSources() {
        let closed = CoastalMix(opening: 0)
        XCTAssertEqual(closed.window(progress: 0.5), 0)
        XCTAssertEqual(CoastalMix().window(progress: 0.5), 1)
        XCTAssertEqual(CoastalMix().window(progress: 1), 0, accuracy: 0.0001)
        let gust = CoastalWeather(seconds: 9, opening: 0)
        let glass = CoastalWeather(seconds: 9 + CoastalWeather.crossing, opening: 0)
        XCTAssertEqual(gust.gust, glass.glass, accuracy: 0.0001)
        XCTAssertLessThan(CoastalWeather(seconds: 9, opening: 1).glass, gust.glass)
        func energy(_ mix: CoastalMix) -> Float {
            var score = CoastalScore(rate: 8000)
            return (0..<16000).reduce(Float.zero) { total, frame in
                let (l, r) = score.sample(frame: frame, mode: .focus, mix: mix, progress: nil, pulse: 0)
                return total + l*l + r*r
            }
        }
        let silence = CoastalMix(opening: 0, surf: 0, wind: 0, rain: 0)
        XCTAssertEqual(energy(silence), 0)
        for key in [\CoastalMix.surf, \.wind, \.rain] {
            var mix = silence
            mix[keyPath: key] = 1
            let shut = energy(mix)
            XCTAssertGreaterThan(shut, 0)
            mix.opening = 1
            if key == \CoastalMix.rain { XCTAssertLessThan(energy(mix), shut) }
            else { XCTAssertGreaterThan(energy(mix), shut) }
        }
    }

    func testCoastLeavesBaselineAndAlarmAlone() {
        for mode in [SoundscapeMode.bedside, .sleep, .transit, .study] {
            var state = KernelControlState(mode: mode, isPlaying: true, wakeChimeActive: mode == .study)
            let baseline = SoundscapeKernel(sampleRate: 8000)
            baseline.updateControl(state)
            let trial = SoundscapeKernel(sampleRate: 8000)
            state.coast = CoastalMix()
            trial.updateControl(state)
            XCTAssertEqual(render(baseline, frames: 8000), render(trial, frames: 8000))
        }
    }

    func testReadingAndCodingLearnAndUndoIndependently() throws {
        let old = PersonalSoundscapeProfile()
        var profile = old
        for mode in [SoundscapeMode.focus, .study] {
            let pair = ListeningPair(mode: mode, profile: profile, mix: mode.defaultParams,
                                     coast: CoastalMix(), speaker: false, swap: true)
            XCTAssertEqual(pair.variants[1], mode.defaultParams)
            let clips = try pair.render(seconds: 2)
            XCTAssertNotEqual(clips[0].left, clips[1].left)
            func energy(_ clip: ListeningPair.Passage) -> Double {
                zip(clip.left, clip.right).reduce(0) { $0 + Double($1.0 * $1.0 + $1.1 * $1.1) }
            }
            XCTAssertGreaterThan(energy(clips[0]), 0)
            XCTAssertEqual(energy(clips[0]), energy(clips[1]), accuracy: 0.0001)
            profile.choose(pair.variants[0], for: mode)
            let next = ListeningPair(mode: mode, profile: profile, mix: mode.defaultParams,
                                     coast: nil, speaker: false, swap: false)
            XCTAssertEqual(next.variants[0], pair.variants[0])
        }
        profile = try JSONDecoder().decode(PersonalSoundscapeProfile.self, from: JSONEncoder().encode(profile))
        let reading = profile.tunedParams(for: .study, health: nil)
        profile.undoComparison(for: .focus)
        XCTAssertEqual(profile.tunedParams(for: .study, health: nil), reading)
        XCTAssertFalse(profile.canUndoComparison(for: .focus))
        profile.undoComparison(for: .study)
        XCTAssertEqual(profile.preferredParamsByMode, old.preferredParamsByMode)
        XCTAssertEqual(profile.totalSessions, 0)
    }

    func testCrossRateContinuationKeepsWeatherChordAndStep() {
        let first = SoundscapeKernel(sampleRate: 8000)
        let second = SoundscapeKernel(sampleRate: 12000)
        var state = KernelControlState(mode: .focus, isPlaying: true)
        state.coast = CoastalMix(opening: 0.2)
        first.updateControl(state)
        _ = render(first, frames: 45123)
        state.start = first.position
        state.revision = 1
        second.updateControl(state)
        _ = render(first, frames: 16000)
        _ = render(second, frames: 24000)
        XCTAssertEqual(first.position.seconds, second.position.seconds, accuracy: 0.001)
        XCTAssertEqual(first.position.chord, second.position.chord)
        XCTAssertEqual(first.position.step, second.position.step)
        XCTAssertEqual(first.position.seed, second.position.seed)
        XCTAssertEqual(first.position.nextStep, second.position.nextStep, accuracy: 0.001)
        XCTAssertEqual(second.coastalCounts.notes, 1)
    }

    func testTransferRejectsExpiryAlarmAndPartialData() throws {
        let now = Date()
        func offer(_ mode: SoundscapeMode, dawn: Bool = false, seconds: Double = 1) -> SessionTransfer {
            SessionTransfer(id: UUID(), capturedAt: now, mode: mode, params: mode.defaultParams,
                            layers: .init(), coast: nil, cursor: MusicPosition(seconds: seconds),
                            heldChord: 3, session: .init(durationSeconds: 100, elapsedSeconds: 66, dawnEnabled: dawn),
                            arrival: nil, volume: 0)
        }
        let valid = offer(.focus)
        XCTAssertEqual(valid.resumedSession(at: now.addingTimeInterval(4))?.remainingSeconds, 30)
        for mode in [SoundscapeMode.sleep, .bedside, .adaptive] { XCTAssertNil(offer(mode).resumedSession(at: now)) }
        XCTAssertNil(offer(.focus, dawn: true).resumedSession(at: now))
        XCTAssertNil(offer(.focus, seconds: 1e30).resumedSession(at: now))
        XCTAssertNil(valid.resumedSession(at: now.addingTimeInterval(35)))
        XCTAssertNil(valid.resumedSession(at: now.addingTimeInterval(-2)))
        let data = try TransferFrame.encode(valid)
        var frame = TransferFrame()
        XCTAssertNil(try frame.receive(data.dropLast()))
        XCTAssertEqual(try frame.receive(Data([10])), valid)
        var invalid = TransferFrame()
        XCTAssertThrowsError(try invalid.receive(Data(repeating: 0, count: 20_000)))
    }

    func testTransitRecedesThenRecoversForDelay() {
        let now = Date()
        let arrival = now.addingTimeInterval(120)
        XCTAssertEqual(TransitEnvelope.gain(arrival: nil, now: now), 1)
        XCTAssertLessThan(TransitEnvelope.gain(arrival: arrival, now: now), 0.3)
        XCTAssertEqual(TransitEnvelope.gain(arrival: arrival.addingTimeInterval(600), now: now), 1, accuracy: 0.001)
        XCTAssertEqual(TransitEnvelope.gain(arrival: arrival, now: arrival), 0.18)
    }
}

@MainActor
final class ModeChangeUndoTests: XCTestCase {
    func testUndoBringsBackTheOwnMix() {
        let player = SoundscapePlayer.isolated()
        player.mode = .focus
        player.params.warmth = 0.91
        player.layerMix.isCustomActive = true
        player.layerMix.rain = 0.7
        let params = player.params, layers = player.layerMix

        player.mode = .ocean
        XCTAssertFalse(player.layerMix.isCustomActive)
        XCTAssertEqual(player.discardedMix?.mode, .focus)

        player.restoreDiscardedMix()
        XCTAssertEqual(player.mode, .focus)
        XCTAssertEqual(player.params, params)
        XCTAssertEqual(player.layerMix, layers)
        XCTAssertNil(player.discardedMix)
        XCTAssertFalse(player.isPlaying)
    }

    func testUntouchedSoundsOfferNoUndo() {
        let player = SoundscapePlayer.isolated()
        for mode in [SoundscapeMode.focus, .ocean, .adaptive, .sleep, .focus] {
            player.mode = mode
            XCTAssertNil(player.discardedMix, "\(mode)")
        }
    }

    func testThePageFollowsTheSound() {
        XCTAssertEqual(SoundscapePage(following: .focus), .listen)
        XCTAssertEqual(SoundscapePage(following: .sleep), .sleep)
        XCTAssertEqual(SoundscapePage(following: .bedside), .sleep)
    }
}
