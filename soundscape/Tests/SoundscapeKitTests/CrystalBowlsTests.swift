import XCTest
@testable import SoundscapeKit

final class CrystalBowlsTests: XCTestCase {
    @MainActor
    func testNightSoundCrystalBowlsAppliesBedsideRoom() {
        let suiteName = "crystal-bowls-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }

        let player = SoundscapePlayer.isolated(defaults: defaults)
        NightSound.crystalBowls.apply(to: player)
        XCTAssertEqual(player.mode, .bedside)
        XCTAssertEqual(player.bedsideRoom, .crystalBowls)
        XCTAssertEqual(BedsideRoom.crystalBowls.title, "Crystal Bowls")
        XCTAssertEqual(Set(NightSound.allCases.compactMap(\.room)), Set(BedsideRoom.allCases))
        for sound in NightSound.allCases {
            sound.apply(to: player)
            XCTAssertFalse(player.isPlaying)
            XCTAssertNil(player.headphoneAlarmTargetDate)
            if sound == .deepDrift {
                XCTAssertEqual(player.mode, .sleep)
            } else {
                XCTAssertEqual(player.mode, .bedside)
                XCTAssertEqual(player.bedsideRoom.rawValue, sound.rawValue)
                XCTAssertEqual(player.bedsideRoom.title, sound.title)
            }
        }
    }

    func testCrystalBowlsRenderIsBoundedStereoAudibleAndClickFree() {
        let sampleRate = 48_000
        let totalSeconds = 14
        let block = 1_024

        for speakerVoicing in [false, true] {
            let kernel = SoundscapeKernel(sampleRate: Float(sampleRate))
            kernel.updateControl(KernelControlState(
                mode: .bedside,
                bedsideRoom: .crystalBowls,
                params: SoundscapeMode.bedside.defaultParams,
                volume: 0.85,
                isPlaying: true,
                arcEnvelope: 1.0,
                speakerVoicing: speakerVoicing,
                analysisEnabled: false
            ))

            var left = [Float](repeating: 0, count: block)
            var right = [Float](repeating: 0, count: block)

            var peakL: Float = 0
            var peakR: Float = 0
            var maxChannelDiff: Float = 0
            var maxStep: Float = 0
            var sumL = 0.0
            var sumR = 0.0
            var prevL: Float = 0
            var prevR: Float = 0
            var rendered = 0
            let targetFrames = sampleRate * totalSeconds

            while rendered < targetFrames {
                let count = min(block, targetFrames - rendered)
                kernel.render(left: &left, right: &right, frameCount: count)
                for i in 0..<count {
                    let l = left[i]
                    let r = right[i]
                    XCTAssertTrue(l.isFinite, "Left sample must be finite (speaker=\(speakerVoicing))")
                    XCTAssertTrue(r.isFinite, "Right sample must be finite (speaker=\(speakerVoicing))")
                    peakL = max(peakL, abs(l))
                    peakR = max(peakR, abs(r))
                    maxChannelDiff = max(maxChannelDiff, abs(l - r))
                    maxStep = max(maxStep, abs(l - prevL), abs(r - prevR))
                    prevL = l
                    prevR = r
                    sumL += Double(l)
                    sumR += Double(r)
                }
                rendered += count
            }

            let context = "speakerVoicing=\(speakerVoicing)"
            XCTAssertGreaterThan(peakL, 0.03, "Crystal Bowls left should be audible (\(context))")
            XCTAssertGreaterThan(peakR, 0.03, "Crystal Bowls right should be audible (\(context))")
            XCTAssertLessThanOrEqual(max(peakL, peakR), 0.99, "Crystal Bowls should not clip (\(context))")
            XCTAssertGreaterThan(maxChannelDiff, 0.005, "Crystal Bowls should have stereo presence (\(context))")
            XCTAssertLessThan(abs(sumL / Double(rendered)), 0.01, "Left DC offset too high (\(context))")
            XCTAssertLessThan(abs(sumR / Double(rendered)), 0.01, "Right DC offset too high (\(context))")
            XCTAssertLessThan(maxStep, 0.06, "Crystal Bowls should have smooth attacks without clicks (\(context))")
        }
    }

    func testCrystalBowlsWakeTransitionRecedesSmoothlyWithoutClick() {
        for room in [BedsideRoom.crystalBowls, .resonantBowls, .woodenTrain, .rainOnGlass] {
            checkWake(room)
        }
    }

    private func checkWake(_ room: BedsideRoom) {
        let sampleRate = 48_000
        let kernel = SoundscapeKernel(sampleRate: Float(sampleRate))
        kernel.updateControl(KernelControlState(
            mode: .bedside,
            bedsideRoom: room,
            params: SoundscapeMode.bedside.defaultParams,
            volume: 0.75,
            isPlaying: true,
            arcEnvelope: 1.0,
            analysisEnabled: false
        ))

        let block = 1_024
        var left = [Float](repeating: 0, count: block)
        var right = [Float](repeating: 0, count: block)

        // Render ~1.5 s so a bowl strike is ringing in full bloom.
        for _ in 0..<70 {
            kernel.render(left: &left, right: &right, frameCount: block)
        }
        var prevL = left[block - 1]
        var prevR = right[block - 1]

        // Start the wake chime while the bowl tail is still ringing.
        kernel.updateControl(KernelControlState(
            mode: .bedside,
            bedsideRoom: room,
            params: SoundscapeMode.bedside.defaultParams,
            volume: 0.75,
            isPlaying: true,
            arcEnvelope: 1.0,
            wakeChimeActive: true,
            alarmLevel: 0.25,
            analysisEnabled: false
        ))

        var maxStep: Float = 0
        var peak: Float = 0
        for _ in 0..<40 {
            kernel.render(left: &left, right: &right, frameCount: block)
            for i in 0..<block {
                XCTAssertTrue(left[i].isFinite && right[i].isFinite)
                peak = max(peak, abs(left[i]), abs(right[i]))
                maxStep = max(maxStep, abs(left[i] - prevL), abs(right[i] - prevR))
                prevL = left[i]
                prevR = right[i]
            }
        }
        XCTAssertGreaterThan(peak, 0.05)
        XCTAssertLessThanOrEqual(peak, 1.0)
        XCTAssertLessThan(maxStep, 0.12, "Wake transition while bowl tail rings must remain click-free")
    }
}
