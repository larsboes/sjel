import XCTest
@testable import SleepCore
@testable import SoundscapeKit
@testable import SoundscapeUI

final class SoundscapeKitTests: XCTestCase {
    func testAllModesProduceBoundedNonSilentStereoWithoutDCOrNaN() {
        for mode in SoundscapeMode.allCases {
            let kernel = SoundscapeKernel(sampleRate: 44100)
            kernel.updateControl(KernelControlState(
                mode: mode,
                bedsideRoom: .nightTrain,
                params: mode.defaultParams,
                volume: 0.85,
                isPlaying: true,
                arcEnvelope: 1.0
            ))

            let frames = 22050
            var left = [Float](repeating: 0, count: frames)
            var right = [Float](repeating: 0, count: frames)

            var offset = 0
            while offset < frames {
                let count = min(512, frames - offset)
                left.withUnsafeMutableBufferPointer { lBuf in
                    right.withUnsafeMutableBufferPointer { rBuf in
                        kernel.render(
                            left: lBuf.baseAddress!.advanced(by: offset),
                            right: rBuf.baseAddress!.advanced(by: offset),
                            frameCount: count
                        )
                    }
                }
                offset += count
            }

            var peak: Float = 0
            var sumL: Double = 0
            var sumR: Double = 0
            XCTAssertTrue(left.allSatisfy(\.isFinite) && right.allSatisfy(\.isFinite), "\(mode.rawValue) produced NaN/Inf")
            for i in 0..<frames {
                peak = max(peak, abs(left[i]), abs(right[i]))
                sumL += Double(left[i])
                sumR += Double(right[i])
            }

            XCTAssertGreaterThan(peak, 0.01, "\(mode.rawValue) should produce audible signal")
            XCTAssertLessThanOrEqual(peak, 1.0, "\(mode.rawValue) master limiter should keep peak <= 1.0")
            XCTAssertLessThan(abs(sumL / Double(frames)), 0.02, "\(mode.rawValue) left DC offset too high")
            XCTAssertLessThan(abs(sumR / Double(frames)), 0.02, "\(mode.rawValue) right DC offset too high")
        }
    }

    func testKernelFadesToSilenceWhenPaused() {
        let kernel = SoundscapeKernel(sampleRate: 44100)
        kernel.updateControl(KernelControlState(mode: .relax, volume: 0.8, isPlaying: true))

        var left = [Float](repeating: 0, count: 4096)
        var right = [Float](repeating: 0, count: 4096)
        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 4096)
            }
        }

        kernel.updateControl(KernelControlState(mode: .relax, volume: 0.8, isPlaying: false))
        for _ in 0..<8 {
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 4096)
                }
            }
        }

        let tailPeak = left.suffix(256).map { abs($0) }.max() ?? 1
        XCTAssertLessThan(tailPeak, 0.002, "Paused kernel should fade smoothly to silence")
    }

    func testSessionArcPhases() {
        var session = SoundscapeSession(durationSeconds: 3000, elapsedSeconds: 60, dawnEnabled: false)
        XCTAssertEqual(session.phase(for: .focus), .easeIn)

        session.elapsedSeconds = 1500
        XCTAssertEqual(session.phase(for: .focus), .steady)

        session.elapsedSeconds = 2700
        XCTAssertEqual(session.phase(for: .focus), .ebb)

        var bedside = SoundscapeSession(durationSeconds: 1500, elapsedSeconds: 1350, dawnEnabled: true)
        XCTAssertEqual(bedside.phase(for: .bedside), .dawn)
        bedside.elapsedSeconds = 1500
        XCTAssertTrue(bedside.isFinished)
    }

    func testStayHereKeepsChordButNotIdenticalAudioAndReleases() {
        let kernel = SoundscapeKernel(sampleRate: 8000)
        var state = KernelControlState(mode: .focus, isPlaying: true, analysisEnabled: false)
        state.heldChord = 3
        kernel.updateControl(state)
        func renderSecond() -> [Float] {
            var left = [Float](repeating: 0, count: 8000)
            var right = left
            kernel.render(left: &left, right: &right, frameCount: 8000)
            return left
        }
        let first = renderSecond()
        for _ in 0..<18 {
            let samples = renderSecond()
            XCTAssertEqual(kernel.soundingChord, 3)
            XCTAssertNotEqual(first, samples)
            XCTAssertTrue(samples.contains { abs($0) > 0.001 })
        }
        state.heldChord = nil
        kernel.updateControl(state)
        for _ in 0..<20 { _ = renderSecond() }
        XCTAssertNotEqual(kernel.soundingChord, 3)
        XCTAssertFalse(SoundscapeMode.adaptive.supportsHold)
        XCTAssertFalse(SoundscapeMode.bedside.supportsHold)
        XCTAssertFalse(SoundscapeMode.sleep.supportsHold)
    }

    func testPresetStoreRoundTrip() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("soundscape-test-\(UUID().uuidString)")
            .appendingPathComponent("presets.json")
        let store = SoundscapePresetStore(fileURL: tmp)
        let preset = SoundscapeCustomPreset(
            name: "Late Train",
            mode: .transit,
            bedsideRoom: .nightTrain,
            params: SoundscapeMode.transit.defaultParams
        )
        try store.save([preset])
        let loaded = try store.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.name, "Late Train")
        XCTAssertEqual(loaded.first?.mode, .transit)
    }

    @MainActor
    func testHeadphoneOnlyWakeGuardBlocksSpeaker() {
        let player = SoundscapePlayer.isolated()
        let blocked = player.triggerHeadphoneOnlyWakeUp(
            overrideRouteStatus: AudioRouteStatus(outputName: "iPhone Speaker", isHeadphones: false)
        )
        XCTAssertFalse(blocked)
        XCTAssertFalse(player.wakeChimeActive)
        XCTAssertNotNil(player.wakeGuardBlockedReason)
    }

    func testHealthSleepSummaryAdaptiveScale() {
        let lowSleep = HealthSleepSummary(lastSleepHours: 5.2, hrvMs: 28)
        XCTAssertLessThan(lowSleep.adaptiveEnergyScale, 0.80)

        let rested = HealthSleepSummary(lastSleepHours: 8.3, hrvMs: 65)
        XCTAssertGreaterThan(rested.adaptiveEnergyScale, 1.0)
    }

    @MainActor
    func testSharedStoreAndHealthUpdate() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("soundscape-shared-\(UUID().uuidString).json")
        let sharedStore = SoundscapeSharedStore(fileURL: tmp)
        let presetStore = SoundscapePresetStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("p-\(UUID().uuidString).json")
        )
        // Own defaults and profile store: the standard ones hold state from other tests and the app.
        let suiteName = "soundscape-shared-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }
        let profileStore = PersonalSoundscapeProfileStore(
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("profile-\(UUID().uuidString).json")
        )
        let player = SoundscapePlayer(
            presetStore: presetStore, sharedStore: sharedStore, profileStore: profileStore, defaults: defaults
        )
        player.updateHealthSummary(HealthSleepSummary(lastSleepHours: 5.5, hrvMs: 30))

        let loaded = sharedStore.load()
        XCTAssertEqual(loaded.healthSummary?.lastSleepHours, 5.5)
        XCTAssertEqual(loaded.mode, .adaptive)
    }

    // MARK: - Sleep cycles

    /// 23:00 local on a fixed day, so the night rule sees a real night.
    private let night0 = Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 21, hour: 23))!

    /// A Watch-style night: onset after `latency` min, then cycles of `cycle` min, each ending in
    /// 15 minutes of REM.
    private func stagedNight(start: Date, latency: Double, cycle: Double, cycles: Int, source: String = "watch") -> [SleepSegment] {
        var out = [SleepSegment(source: source, stage: .inBed, start: start, end: start.addingTimeInterval(latency * 60))]
        var t = start.addingTimeInterval(latency * 60)
        for _ in 0..<cycles {
            let remStart = t.addingTimeInterval((cycle - 15) * 60)
            out.append(SleepSegment(source: source, stage: .core, start: t, end: remStart))
            let end = t.addingTimeInterval(cycle * 60)
            out.append(SleepSegment(source: source, stage: .rem, start: remStart, end: end))
            t = end
        }
        return out
    }

    func testNightRuleKeepsOneSourcePerNight() {
        let watch = stagedNight(start: night0, latency: 12, cycle: 90, cycles: 5)
        let phone = [SleepSegment(source: "phone", stage: .asleep, start: night0, end: night0.addingTimeInterval(4 * 3600))]
        let nap = [SleepSegment(source: "watch", stage: .core,
                                start: night0.addingTimeInterval(16 * 3600), end: night0.addingTimeInterval(16.5 * 3600))]
        let nights = SleepNights.nights(watch + phone + nap)
        XCTAssertEqual(nights.count, 1)
        XCTAssertEqual(nights.first?.source, "watch")
        XCTAssertEqual((nights.first?.asleepSeconds ?? 0) / 3600, 7.5, accuracy: 0.01)
    }

    func testProfileLearnsCycleAndLatency() {
        var segments: [SleepSegment] = []
        for day in 0..<4 {
            segments += stagedNight(start: night0.addingTimeInterval(Double(day) * 86400), latency: 18, cycle: 96, cycles: 4)
        }
        let profile = SleepProfile.estimate(from: SleepNights.nights(segments))
        XCTAssertTrue(profile.isPersonal)
        XCTAssertEqual(profile.cycleMinutes, 96, accuracy: 0.01)
        XCTAssertEqual(profile.latencyMinutes, 18, accuracy: 0.01)
        XCTAssertEqual(profile.nights, 4)

        let few = SleepProfile.estimate(from: SleepNights.nights(stagedNight(start: night0, latency: 10, cycle: 100, cycles: 3)))
        XCTAssertFalse(few.isPersonal)
        XCTAssertEqual(few.cycleMinutes, 90)
    }

    func testPlanAimsForLatestCycleEndInWindow() {
        let onset = night0
        let windowEnd = onset.addingTimeInterval(7.75 * 3600)
        let plan = WakePlan(onset: onset, cycleMinutes: 90, windowStart: windowEnd.addingTimeInterval(-30 * 60), windowEnd: windowEnd)
        XCTAssertEqual(plan.targetCycle, 5)
        XCTAssertEqual(plan.target, onset.addingTimeInterval(7.5 * 3600))

        let narrow = WakePlan(onset: onset, cycleMinutes: 90,
                              windowStart: onset.addingTimeInterval(7.6 * 3600), windowEnd: onset.addingTimeInterval(7.9 * 3600))
        XCTAssertNil(narrow.targetCycle)
        XCTAssertEqual(narrow.target, narrow.windowEnd)
    }

    func testWakeRule() {
        let plan = WakePlan(onset: night0, cycleMinutes: 90,
                            windowStart: night0.addingTimeInterval(7.25 * 3600), windowEnd: night0.addingTimeInterval(7.75 * 3600))
        let target = plan.target
        XCTAssertNil(WakeRule.decide(now: plan.windowStart.addingTimeInterval(-60), plan: plan, restless: true))
        XCTAssertNil(WakeRule.decide(now: target.addingTimeInterval(-10 * 60), plan: plan, restless: false))
        XCTAssertEqual(WakeRule.decide(now: target.addingTimeInterval(-10 * 60), plan: plan, restless: true), .movementAtCycleEnd)
        XCTAssertEqual(WakeRule.decide(now: target, plan: plan, restless: false), .cycleEnd)
        XCTAssertEqual(WakeRule.decide(now: plan.windowEnd, plan: plan, restless: false), .deadline)
    }

    func testMovementOnsetAfterWakingBout() {
        var log = MovementLog(start: night0)
        XCTAssertNil(log.onset())
        for _ in 0..<5 { log.append(8) }      // settling in
        for _ in 0..<20 { log.append(0) }     // asleep at minute 5
        XCTAssertEqual(log.onset(), night0.addingTimeInterval(5 * 60))
        for _ in 0..<12 { log.append(9) }     // awake at minute 25..36
        XCTAssertNil(log.onset(), "awake again: no onset until 15 quiet minutes follow the bout")
        for _ in 0..<15 { log.append(1) }
        XCTAssertEqual(log.onset(), night0.addingTimeInterval(37 * 60))
        log.append(5); log.append(0); log.append(6)
        XCTAssertTrue(log.restless)

        var still = MovementLog(start: night0)
        for _ in 0..<40 { still.append(0) }
        XCTAssertNil(still.onset(), "a phone on the nightstand sees nothing")
    }

    func testNightLogRoundTrip() throws {
        var log = MovementLog(start: night0)
        log.append(4)
        let record = NightRecord(
            bedtime: night0, onset: night0.addingTimeInterval(900),
            windowStart: night0.addingTimeInterval(7 * 3600), windowEnd: night0.addingTimeInterval(7.5 * 3600),
            cycleMinutes: 90, plannedWake: night0.addingTimeInterval(7.25 * 3600),
            wake: night0.addingTimeInterval(7.75 * 3600 - 1800), reason: .cycleEnd,
            stoppedAt: night0.addingTimeInterval(7.3 * 3600), sound: .warmRain, movement: log
        )
        let store = NightLogStore(fileURL: FileManager.default.temporaryDirectory.appending(path: "nights-\(UUID()).json"))
        try store.save([record])
        let loaded = try store.load()
        XCTAssertEqual(loaded, [record])
        XCTAssertEqual(loaded.first?.cycles ?? 0, 4.67, accuracy: 0.01)
    }

    // A second difference emphasizes the rain texture and rejects most of the low pads.
    private func highBandEnergy(_ samples: [Float]) -> Double {
        var energy = 0.0
        for i in 2..<samples.count {
            let d = Double(samples[i]) - 2 * Double(samples[i - 1]) + Double(samples[i - 2])
            energy += d * d
        }
        return energy
    }

    func testSpeakerVoicingQuietsNoiseBed() {
        func brightEnergy(speaker: Bool) -> Double {
            let kernel = SoundscapeKernel(sampleRate: 44100)
            kernel.updateControl(KernelControlState(mode: .bedside, bedsideRoom: .warmRain,
                                                    params: SoundscapeMode.bedside.defaultParams,
                                                    volume: 0.8, isPlaying: true, speakerVoicing: speaker))
            var l = [Float](repeating: 0, count: 4096), r = l
            var sum = 0.0
            for block in 0..<40 {
                kernel.render(left: &l, right: &r, frameCount: 4096)
                if block >= 20 { sum += highBandEnergy(l) }
            }
            return sum
        }
        XCTAssertLessThan(brightEnergy(speaker: true), brightEnergy(speaker: false) * 0.6)
    }

    func testWarmRainHasGentleTextureVariationInBothChannels() {
        let sampleRate = 48_000
        for speaker in [false, true] {
            let kernel = SoundscapeKernel(sampleRate: Float(sampleRate))
            kernel.updateControl(KernelControlState(mode: .bedside, bedsideRoom: .warmRain,
                                                    params: SoundscapeMode.bedside.defaultParams,
                                                    volume: 0.8, isPlaying: true, speakerVoicing: speaker,
                                                    analysisEnabled: false))
            var left = [Float](repeating: 0, count: sampleRate), right = left
            var levelsL = [Double](), levelsR = [Double]()
            for second in 0..<35 {
                kernel.render(left: &left, right: &right, frameCount: sampleRate)
                if second >= 3 {
                    levelsL.append(10 * log10(highBandEnergy(left) / Double(sampleRate)))
                    levelsR.append(10 * log10(highBandEnergy(right) / Double(sampleRate)))
                }
            }
            for (index, levels) in [levelsL, levelsR].enumerated() {
                let context = "speaker voicing: \(speaker), channel: \(index)"
                let average = levels.reduce(0, +) / Double(levels.count)
                XCTAssertGreaterThan(average, speaker ? -80 : -73, context)
                let spread = levels.max()! - levels.min()!
                XCTAssertGreaterThan(spread, 1, context)
                XCTAssertLessThan(spread, 5, context)
                let largestStep = zip(levels, levels.dropFirst()).map { abs($1 - $0) }.max()!
                XCTAssertLessThan(largestStep, 1.7, context)
            }
        }
    }

    func testDefaultMixLimitsBrightNoise() {
        let sampleRate = 48_000.0
        let w = 2 * Double.pi * 1_500 / sampleRate
        let c = cos(w), a = 1 + sin(w) / sqrt(2)
        let b = (1 + c) / (2 * a)
        let cases: [(mode: SoundscapeMode, speaker: Bool, limit: Double)] = [
            (.focus, false, 0.005), (.rain, false, 0.16), (.rain, true, 0.027)
        ]
        for (mode, speaker, limit) in cases {
            let kernel = SoundscapeKernel(sampleRate: Float(sampleRate))
            kernel.updateControl(KernelControlState(mode: mode, params: mode.defaultParams, volume: 0.78,
                                                    isPlaying: true, speakerVoicing: speaker))
            let frames = 480
            var left = [Float](repeating: 0, count: frames), right = left
            var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
            var fullEnergy = 0.0, highEnergy = 0.0
            for block in 0..<400 {
                kernel.render(left: &left, right: &right, frameCount: frames)
                for sample in right { // The right channel contains the bright texture bed.
                    let x = Double(sample)
                    let y = b * (x - 2 * x1 + x2) + (2 * c * y1 - (2 - a) * y2) / a
                    (x2, x1, y2, y1) = (x1, x, y1, y)
                    if block >= 100 {
                        fullEnergy += x * x
                        highEnergy += y * y
                    }
                }
            }
            XCTAssertGreaterThan(fullEnergy, 0)
            XCTAssertLessThan(highEnergy / fullEnergy, limit, "\(mode.title), speaker voicing: \(speaker)")
        }
    }

    private func record(bedtime: Date, wakeAfter hours: Double, reason: WakeReason = .cycleEnd,
                        feeling: WakeFeeling? = nil) -> NightRecord {
        var r = NightRecord(
            bedtime: bedtime, onset: nil,
            windowStart: bedtime.addingTimeInterval((hours - 0.5) * 3600), windowEnd: bedtime.addingTimeInterval(hours * 3600),
            cycleMinutes: 90, plannedWake: bedtime.addingTimeInterval(hours * 3600),
            wake: bedtime.addingTimeInterval(hours * 3600), reason: reason,
            stoppedAt: bedtime.addingTimeInterval(hours * 3600 + 300), sound: .warmRain, movement: MovementLog(start: bedtime)
        )
        r.feeling = feeling
        return r
    }

    func testCalendarMovesWakeOnlyEarlierAndNotIntoTheNight() {
        let usual = night0.addingTimeInterval(8 * 3600) // 07:00
        let early = MorningEvent(title: "Train", start: night0.addingTimeInterval(8.5 * 3600)) // 07:30
        XCTAssertEqual(CalendarWake.latestWake(usual: usual, event: early, readyMinutes: 60, now: night0),
                       night0.addingTimeInterval(7.5 * 3600))
        let late = MorningEvent(title: "Lunch", start: night0.addingTimeInterval(13 * 3600))
        XCTAssertEqual(CalendarWake.latestWake(usual: usual, event: late, readyMinutes: 60, now: night0), usual)
        let tooSoon = MorningEvent(title: "Flight", start: night0.addingTimeInterval(3 * 3600))
        XCTAssertEqual(CalendarWake.latestWake(usual: usual, event: tooSoon, readyMinutes: 60, now: night0), usual)
    }

    func testCalibrationReadsWatchOnsetAndStageAtWake() {
        // App bedtime 22:40; the Watch night starts 23:00 with 12 min latency, so onset is 23:12.
        var records: [NightRecord] = []
        var segments: [SleepSegment] = []
        for day in 0..<3 {
            let start = night0.addingTimeInterval(Double(day) * 86400)
            segments += stagedNight(start: start, latency: 12, cycle: 90, cycles: 5)
            // Wake 5 min before the end of cycle 5 → inside its REM.
            records.append(record(bedtime: start.addingTimeInterval(-20 * 60), wakeAfter: (20 + 12 + 450 - 5) / 60.0))
        }
        let annotated = NightCalibration.annotate(records, with: SleepNights.nights(segments))
        XCTAssertEqual(annotated.first?.watchOnset, night0.addingTimeInterval(12 * 60))
        XCTAssertEqual(annotated.first?.stageAtWake, .rem)
        XCTAssertEqual(NightCalibration.latencyFromStart(annotated) ?? 0, 32, accuracy: 0.01)
        XCTAssertNil(NightCalibration.latencyFromStart(Array(annotated.prefix(2))))
    }

    func testEarlyWakeTurnsOffWhenItFeelsWorse() {
        let worse = (0..<4).map { _ in record(bedtime: night0, wakeAfter: 7, reason: .movementAtCycleEnd, feeling: .groggy) }
            + (0..<4).map { _ in record(bedtime: night0, wakeAfter: 7, reason: .cycleEnd, feeling: .fresh) }
        XCTAssertEqual(NightCalibration.earlyWakeHelps(worse), false)
        let same = (0..<4).map { _ in record(bedtime: night0, wakeAfter: 7, reason: .movementAtCycleEnd, feeling: .fresh) }
            + (0..<4).map { _ in record(bedtime: night0, wakeAfter: 7, reason: .cycleEnd, feeling: .okay) }
        XCTAssertEqual(NightCalibration.earlyWakeHelps(same), true)
        XCTAssertNil(NightCalibration.earlyWakeHelps(Array(worse.prefix(5))))
        let plan = WakePlan(onset: night0, cycleMinutes: 90,
                            windowStart: night0.addingTimeInterval(7.25 * 3600), windowEnd: night0.addingTimeInterval(7.75 * 3600))
        let near = plan.target.addingTimeInterval(-300)
        XCTAssertEqual(WakeRule.decide(now: near, plan: plan, restless: true), .movementAtCycleEnd)
        XCTAssertNil(WakeRule.decide(now: near, plan: plan, restless: true, allowEarly: false))
    }

    func testOldNightLogWithoutNewFieldsStillLoads() throws {
        let json = """
        [{"bedtime":"2026-09-21T21:00:00Z","cycleMinutes":90,"id":"\(UUID().uuidString)",
          "movement":{"epochs":[0,4],"start":"2026-09-21T21:00:00Z"},"plannedWake":"2026-09-22T04:30:00Z",
          "sound":"warmRain","stoppedAt":"2026-09-22T05:00:00Z","windowEnd":"2026-09-22T05:00:00Z",
          "windowStart":"2026-09-22T04:30:00Z"}]
        """
        let url = FileManager.default.temporaryDirectory.appending(path: "old-\(UUID()).json")
        try Data(json.utf8).write(to: url)
        let loaded = try NightLogStore(fileURL: url).load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertNil(loaded.first?.feeling)
    }

    func testRecoveryScoreAndPersonalProfileLearning() throws {
        let peak = HealthSleepSummary(lastSleepHours: 8.2, hrvMs: 72, restingHeartRate: 54)
        XCTAssertEqual(peak.recoveryState, .peak)
        XCTAssertGreaterThanOrEqual(peak.recoveryScore, 84)

        let low = HealthSleepSummary(lastSleepHours: 5.0, hrvMs: 28, restingHeartRate: 76)
        XCTAssertEqual(low.recoveryState, .deepRecovery)
        XCTAssertLessThan(low.recoveryScore, 50)

        var profile = PersonalSoundscapeProfile()
        var morningComps = DateComponents(year: 2026, month: 11, day: 24, hour: 9, minute: 0)
        morningComps.timeZone = Calendar.current.timeZone
        let morning = Calendar.current.date(from: morningComps)!

        profile.recordModePlay(.ocean, at: morning)
        profile.recordModePlay(.ocean, at: morning)
        let suggestion = profile.suggestion(at: morning, health: peak)
        XCTAssertEqual(suggestion.mode, .ocean)
        XCTAssertTrue(suggestion.isLearnedHabit)

        let url = FileManager.default.temporaryDirectory.appending(path: "profile-\(UUID()).json")
        let store = PersonalSoundscapeProfileStore(fileURL: url)
        try store.save(profile)
        let reloaded = try store.load()
        XCTAssertEqual(reloaded.favoriteMode(for: .morning), .ocean)
    }

    func testCustomLayerMixAndBiometricsProduceValidAudio() {
        let bio = BiometricContext(heartRateBpm: 92, motionCadence: 0.6)
        XCTAssertGreaterThan(bio.pulseScale, 1.0)
        XCTAssertLessThanOrEqual(bio.pulseScale, 1.2)

        let mix = SoundscapeLayerMix(isCustomActive: true, rain: 0.5, ocean: 0.4, fire: 0.3, wind: 0.2, harmonics: 0.8, binauralHz: 10.0)
        let kernel = SoundscapeKernel(sampleRate: 44100)
        kernel.updateControl(KernelControlState(
            mode: .focus,
            params: SoundscapeMode.focus.defaultParams,
            volume: 0.8,
            isPlaying: true,
            layerMix: mix,
            biometricPulseScale: Float(bio.pulseScale)
        ))

        let frames = 8192
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }
        let peak = max(left.map { abs($0) }.max() ?? 0, right.map { abs($0) }.max() ?? 0)
        XCTAssertGreaterThan(peak, 0.01)
        XCTAssertLessThanOrEqual(peak, 1.0)
    }

    func testNapPlansAndWakeRuleForPowerAndCycleNaps() {
        let power = NapPlan.make(start: night0, kind: .powerNap, profile: .standard, durationMinutes: 25)
        XCTAssertEqual(power.windowEnd, night0.addingTimeInterval(25 * 60))
        XCTAssertNil(power.targetCycle)
        XCTAssertEqual(WakeRule.decide(now: power.windowEnd, plan: power, restless: false, kind: .powerNap), .napEnd)

        let cycle = NapPlan.make(start: night0, kind: .cycleNap, profile: .standard, durationMinutes: 103)
        XCTAssertEqual(cycle.targetCycle, 1)
        XCTAssertEqual(cycle.target, night0.addingTimeInterval((8 + 90) * 60))
        XCTAssertEqual(WakeRule.decide(now: cycle.target, plan: cycle, restless: false, kind: .cycleNap), .cycleEnd)

        let timed = NapPlan.make(start: night0, kind: .timedNap, profile: .standard, durationMinutes: 45)
        XCTAssertEqual(timed.windowEnd, night0.addingTimeInterval(45 * 60))
        XCTAssertEqual(timed.windowStart, night0.addingTimeInterval(40 * 60))
    }

    func testLegacyTrainValuesDecodeAsGenericOnes() throws {
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode([SleepSessionKind].self, from: Data(#"["trainCommute","powerNap"]"#.utf8)), [.timedNap, .powerNap])
        XCTAssertEqual(try decoder.decode([WakeReason].self, from: Data(#"["trainArrival","napEnd"]"#.utf8)), [.arrival, .napEnd])
        XCTAssertEqual(try decoder.decode([SleepSessionKind].self, from: JSONEncoder().encode([SleepSessionKind.timedNap])), [.timedNap])
        XCTAssertThrowsError(try decoder.decode([WakeReason].self, from: Data(#"["bogus"]"#.utf8)))
    }

    @MainActor
    func testSleepControllerHeadphoneGuardAndArrival() throws {
        let suiteName = "sleep-guard-test-\(UUID())"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }

        let logURL = FileManager.default.temporaryDirectory.appending(path: "sleep-guard-\(UUID()).json")
        let controller = SleepCycleController(logStore: NightLogStore(fileURL: logURL), defaults: defaults)
        let player = SoundscapePlayer.isolated()

        var wristReasons: [WakeReason] = []
        controller.onWake = { wristReasons.append($0) }

        // Any nap kind can be headphones-only for one session without touching the saved setting.
        controller.startNap(kind: .powerNap, minutes: 30, headphoneOnly: true, player: player, now: night0)
        XCTAssertEqual(controller.activeKind, .powerNap)
        XCTAssertTrue(controller.effectiveHeadphoneOnlyWake)
        XCTAssertFalse(controller.headphoneOnlyWake)
        XCTAssertEqual(controller.phase, .windDown)

        // Arrival with speaker only: audio must be blocked, phase moves to waking, Watch haptic still fires.
        let speaker = AudioRouteStatus(outputName: "iPhone Speaker", isHeadphones: false)
        controller.beginWake(reason: .arrival, player: player, now: night0.addingTimeInterval(15 * 60), overrideRouteStatus: speaker)
        XCTAssertEqual(controller.phase, .waking)
        XCTAssertEqual(controller.wakeReason, .arrival)
        XCTAssertTrue(controller.wakeGuardBlocked)
        XCTAssertFalse(player.wakeChimeActive)
        XCTAssertEqual(wristReasons, [.arrival])

        // Reconnecting headphones during .waking unblocks the dawn ramp and chime.
        let airpods = AudioRouteStatus(outputName: "AirPods Pro", isHeadphones: true)
        controller.tick(player: player, now: night0.addingTimeInterval(15 * 60 + 90), overrideRouteStatus: airpods)
        XCTAssertFalse(controller.wakeGuardBlocked)
        XCTAssertTrue(player.wakeChimeActive)

        controller.stop(player: player, now: night0.addingTimeInterval(18 * 60))
        XCTAssertEqual(controller.history.first?.sessionKind, .powerNap)
        XCTAssertEqual(controller.history.first?.reason, .arrival)

        // The next nap without the option falls back to the saved setting.
        controller.startNap(kind: .timedNap, minutes: 45, player: player, now: night0.addingTimeInterval(3600))
        XCTAssertFalse(controller.effectiveHeadphoneOnlyWake)
    }

    func testAudioRouteStatusStereoCheck() {
        XCTAssertTrue(AudioRouteStatus(outputName: "WH-1000XM5", isHeadphones: true, channelCount: 2).isStereoHeadphones)
        XCTAssertFalse(AudioRouteStatus(outputName: "HFP Mono", isHeadphones: true, channelCount: 1).isStereoHeadphones)
        XCTAssertFalse(AudioRouteStatus(outputName: "MacBook Pro Speakers", isHeadphones: false, channelCount: 2).isStereoHeadphones)
    }

    func testBinauralHeadphoneLayerRequiresStereoHeadphonesAndPreservesLR() {
        let defaultMix = SoundscapeLayerMix()
        XCTAssertFalse(defaultMix.binauralEnabled, "Binaural layer must be off by default")

        let kernel = SoundscapeKernel(sampleRate: 44100)
        let mix = SoundscapeLayerMix(
            isCustomActive: true,
            rain: 0,
            ocean: 0,
            fire: 0,
            wind: 0,
            harmonics: 0,
            binauralEnabled: true,
            binauralLevel: 0.8,
            binauralCarrierHz: 180,
            binauralBeatHz: 12
        )

        // With stereo headphones: left and right channels diverge (independent L/R carriers).
        kernel.updateControl(KernelControlState(
            mode: .focus,
            params: SoundscapeMode.focus.defaultParams,
            volume: 0.9,
            isPlaying: true,
            layerMix: mix,
            isStereoHeadphones: true
        ))
        var left = [Float](repeating: 0, count: 4096)
        var right = [Float](repeating: 0, count: 4096)
        for _ in 0..<4 {
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 4096)
                }
            }
        }
        let maxChannelDiff = zip(left, right).map { abs($0 - $1) }.max() ?? 0
        XCTAssertGreaterThan(maxChannelDiff, 0.02, "Independent L/R binaural carriers should differ across stereo channels")

        // When headphones disconnect / route is mono/speaker, binaural layer fades out smoothly.
        kernel.updateControl(KernelControlState(
            mode: .focus,
            params: SoundscapeMode.focus.defaultParams,
            volume: 0.9,
            isPlaying: true,
            layerMix: mix,
            isStereoHeadphones: false
        ))
        for _ in 0..<12 {
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 4096)
                }
            }
        }
        let postDisconnectDiff = zip(left.suffix(256), right.suffix(256)).map { abs($0 - $1) }.max() ?? 0
        XCTAssertLessThan(postDisconnectDiff, maxChannelDiff * 0.5, "Binaural L/R carrier difference should fade out when not on stereo headphones")
    }

    @MainActor
    func testPinnedModesPersistenceAndMinimumCount() {
        let suiteName = "pinned-modes-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }

        let player = SoundscapePlayer.isolated(defaults: defaults)
        XCTAssertFalse(player.isPinnedMode(.meditate))
        player.togglePinnedMode(.meditate)
        XCTAssertTrue(player.isPinnedMode(.meditate))
        player.togglePinnedMode(.meditate)
        XCTAssertFalse(player.isPinnedMode(.meditate))

        // Cannot unpin below 2 modes.
        for mode in player.pinnedModes {
            player.togglePinnedMode(mode)
        }
        XCTAssertGreaterThanOrEqual(player.pinnedModes.count, 2)
    }

    @MainActor
    func testOptimalWakeOptionsAndAlarmPresets() {
        let suiteName = "alarm-presets-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }

        let logURL = FileManager.default.temporaryDirectory.appending(path: "alarm-presets-\(UUID()).json")
        let controller = SleepCycleController(logStore: NightLogStore(fileURL: logURL), defaults: defaults)

        let options = controller.optimalWakeOptions(from: night0)
        XCTAssertEqual(options.map(\.cycles), [4, 5, 6])
        // Standard profile: 15m latency + 5 * 90m = 465m (7h45m)
        XCTAssertEqual(options[1].wakeAt, night0.addingTimeInterval(465 * 60))
        XCTAssertEqual(options[1].hours, 7.5, accuracy: 0.01)

        controller.wakeHour = 6
        controller.wakeMinute = 15
        controller.windowMinutes = 20
        controller.headphoneOnlyWake = true
        controller.saveCurrentAsAlarmPreset(name: "Early Train")

        let saved = controller.alarmPresets.first { $0.name == "Early Train" }
        XCTAssertNotNil(saved)
        XCTAssertEqual(saved?.hour, 6)
        XCTAssertEqual(saved?.minute, 15)
        XCTAssertEqual(saved?.headphoneOnlyWake, true)

        if let weekend = controller.alarmPresets.first(where: { $0.name == "Weekend" }) {
            controller.applyAlarmPreset(weekend)
            XCTAssertEqual(controller.wakeHour, 8)
            XCTAssertEqual(controller.wakeMinute, 30)
            XCTAssertFalse(controller.headphoneOnlyWake)
        }
    }

    func testBreathPatternPhasesAndMeditationBellKernel() {
        let box = BreathPattern.box
        XCTAssertEqual(box.evaluate(at: 1.0).phase, .inhale)
        XCTAssertEqual(box.evaluate(at: 5.0).phase, .holdIn)
        XCTAssertEqual(box.evaluate(at: 9.0).phase, .exhale)
        XCTAssertEqual(box.evaluate(at: 13.0).phase, .holdOut)
        XCTAssertGreaterThan(box.evaluate(at: 5.0).scale, 0.99)
        XCTAssertLessThan(box.evaluate(at: 13.0).scale, 0.01)

        let kernel = SoundscapeKernel(sampleRate: 44100)
        kernel.updateControl(KernelControlState(
            mode: .meditate,
            params: SoundscapeMode.meditate.defaultParams,
            volume: 0.8,
            isPlaying: true,
            meditationBellTrigger: 1,
            meditationBellPitch: 432.0
        ))
        var left = [Float](repeating: 0, count: 2048)
        var right = [Float](repeating: 0, count: 2048)
        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 2048)
            }
        }
        let peak = left.map { abs($0) }.max() ?? 0
        XCTAssertGreaterThan(peak, 0.01)
        XCTAssertLessThanOrEqual(peak, 1.0)
    }

    func testExpandedLayerElementsProduceValidAudio() {
        let kernel = SoundscapeKernel(sampleRate: 44100)
        let mix = SoundscapeLayerMix(
            isCustomActive: true,
            brownNoise: 0.75,
            thunder: 0.65,
            chimes: 0.60,
            droplets: 0.55,
            harmonics: 0.40
        )
        kernel.updateControl(KernelControlState(
            mode: .brownNoise,
            params: SoundscapeMode.brownNoise.defaultParams,
            volume: 0.85,
            isPlaying: true,
            layerMix: mix
        ))

        var left = [Float](repeating: 0, count: 8192)
        var right = [Float](repeating: 0, count: 8192)
        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 8192)
            }
        }
        let peak = max(left.map { abs($0) }.max() ?? 0, right.map { abs($0) }.max() ?? 0)
        XCTAssertGreaterThan(peak, 0.01)
        XCTAssertLessThanOrEqual(peak, 1.0)
    }

    @MainActor
    func testAnchorsCoverAllModesAndRememberLastBranch() {
        let suiteName = "anchor-branch-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }

        for mode in SoundscapeMode.allCases {
            let anchor = mode.anchor
            if mode != .adaptive && mode != .sleep && mode != .bedside {
                XCTAssertTrue(anchor.branches.contains(mode), "\(mode.rawValue) should be listed in \(anchor.rawValue).branches")
            }
        }

        let player = SoundscapePlayer.isolated(defaults: defaults)
        player.mode = .binaural
        XCTAssertEqual(player.activeAnchor, .focus)

        player.selectAnchor(.nature)
        XCTAssertEqual(player.mode, .rain)
        player.mode = .ocean

        // Returning to Focus restores Deep Flow (.binaural), and returning to Nature restores Ocean.
        player.selectAnchor(.focus)
        XCTAssertEqual(player.mode, .binaural)
        player.selectAnchor(.nature)
        XCTAssertEqual(player.mode, .ocean)

        // Fresh player instance restores last-used branches across launches.
        let relaunched = SoundscapePlayer.isolated(defaults: defaults)
        XCTAssertEqual(relaunched.mode, .ocean)
        relaunched.selectAnchor(.focus)
        XCTAssertEqual(relaunched.mode, .binaural)
    }

    func testColoredNoiseSpectrumsAndAmplitudeModulationProduceValidAudio() {
        func renderEnergy(spectrum: NoiseSpectrum, amPreset: AmplitudeModulationPreset) -> (peak: Float, highRatio: Double) {
            let kernel = SoundscapeKernel(sampleRate: 44100)
            var mix = SoundscapeLayerMix(noiseSpectrum: spectrum)
            mix.amPreset = amPreset
            kernel.updateControl(KernelControlState(
                mode: .brownNoise,
                params: SoundscapeMode.brownNoise.defaultParams,
                volume: 0.85,
                isPlaying: true,
                layerMix: mix
            ))
            let frames = 16384
            var left = [Float](repeating: 0, count: frames)
            var right = [Float](repeating: 0, count: frames)
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
                }
            }
            var peak: Float = 0
            var totalSq = 0.0
            var diffSq = 0.0
            XCTAssertTrue(left.allSatisfy(\.isFinite) && right.allSatisfy(\.isFinite))
            for i in 1..<frames {
                peak = max(peak, abs(left[i]), abs(right[i]))
                let x = Double(left[i])
                let d = Double(left[i] - left[i - 1])
                totalSq += x * x
                diffSq += d * d
            }
            return (peak, totalSq > 0 ? diffSq / totalSq : 0)
        }

        let brown = renderEnergy(spectrum: .brown, amPreset: .off)
        let pink = renderEnergy(spectrum: .pink, amPreset: .alpha)
        let speech = renderEnergy(spectrum: .speechMask, amPreset: .focus)
        let gamma = renderEnergy(spectrum: .pink, amPreset: .gamma)

        for res in [brown, pink, speech, gamma] {
            XCTAssertGreaterThan(res.peak, 0.01)
            XCTAssertLessThanOrEqual(res.peak, 1.0)
        }
        // Speech masking carries noticeably more mid-band energy than deep brown rumble.
        XCTAssertGreaterThan(speech.highRatio, brown.highRatio)
    }

    func testLegacyLayerMixJSONDecodesWithSafeDefaults() throws {
        let json = """
        {"isCustomActive":true,"rain":0.5,"harmonics":0.7}
        """
        let decoded = try JSONDecoder().decode(SoundscapeLayerMix.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.isCustomActive)
        XCTAssertEqual(decoded.rain, 0.5, accuracy: 0.001)
        XCTAssertEqual(decoded.noiseSpectrum, .brown)
        XCTAssertFalse(decoded.amEnabled)
    }

    @MainActor
    func testAlarmEscalationStagesAndStopCallback() {
        let suiteName = "soundscape.tests.escalation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }

        let logURL = FileManager.default.temporaryDirectory.appending(path: "sleep-escalation-\(UUID()).json")
        let controller = SleepCycleController(logStore: NightLogStore(fileURL: logURL), defaults: defaults)
        let player = SoundscapePlayer.isolated()

        XCTAssertEqual(controller.escalationStage(elapsed: 0), 1)
        XCTAssertEqual(controller.escalationStage(elapsed: 15), 2, "Chime starts")
        XCTAssertEqual(SleepCycleController.lastResortStartSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(controller.escalationStage(elapsed: 60), 3, "520 Hz tone joins")
        XCTAssertEqual(controller.escalationStage(elapsed: 90), 4, "System alarm rings")
        XCTAssertLessThan(SleepCycleController.lastResortStartSeconds, SleepCycleController.backupDelay,
                          "The last-resort tone must play before the system alarm takes over")

        var stopCount = 0
        controller.onStopNight = { stopCount += 1 }

        let start = Date(timeIntervalSince1970: 1_764_000_000)
        controller.startNap(kind: .powerNap, minutes: 20, player: player, now: start)
        controller.beginWake(reason: .deadline, player: player, now: start.addingTimeInterval(20 * 60))
        controller.tick(player: player, now: start.addingTimeInterval(20 * 60 + 20))
        XCTAssertTrue(player.wakeChimeActive)
        XCTAssertGreaterThan(player.alarmLevel, 0)

        controller.stop(player: player, now: start.addingTimeInterval(20 * 60 + 25))
        XCTAssertEqual(stopCount, 1)
        XCTAssertFalse(player.wakeChimeActive)
    }

    func testKernelWakeChimeEscalatesAndOverridesQuietBedtimeVolume() {
        func measureRMS(alarmLevel: Float) -> Float {
            let kernel = SoundscapeKernel(sampleRate: 44100)
            kernel.updateControl(KernelControlState(
                mode: .sleep,
                volume: 0.15,
                isPlaying: true,
                arcEnvelope: 1.0,
                wakeChimeActive: true,
                alarmLevel: alarmLevel
            ))
            var left = [Float](repeating: 0, count: 16384)
            var right = [Float](repeating: 0, count: 16384)
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 16384)
                }
            }
            let sumSq = left.reduce(0.0) { $0 + Double($1 * $1) }
            return Float(sqrt(sumSq / Double(left.count)))
        }

        let softRMS = measureRMS(alarmLevel: 0.0)
        let urgentRMS = measureRMS(alarmLevel: 1.0)
        XCTAssertGreaterThan(softRMS, 0.02)
        XCTAssertGreaterThan(urgentRMS, softRMS)
    }

    @MainActor
    func testMiniBarRemainingFormatting() {
        XCTAssertEqual(SoundscapeMiniBar.formattedRemaining(0), "0s left")
        XCTAssertEqual(SoundscapeMiniBar.formattedRemaining(0.4), "1s left")
        XCTAssertEqual(SoundscapeMiniBar.formattedRemaining(45), "45s left")
        XCTAssertEqual(SoundscapeMiniBar.formattedRemaining(59.2), "1m left")
        XCTAssertEqual(SoundscapeMiniBar.formattedRemaining(60), "1m left")
        XCTAssertEqual(SoundscapeMiniBar.formattedRemaining(61), "2m left")
        XCTAssertEqual(SoundscapeMiniBar.formattedRemaining(120), "2m left")
    }

    func testRecentSleepAverageAndOldSnapshotDecoding() throws {
        let summary = HealthSleepSummary(lastSleepHours: 6, recentSleepHours: [6, 7, 8])
        XCTAssertEqual(summary.averageSleepHours7d, 7)
        XCTAssertNil(HealthSleepSummary(lastSleepHours: 6).averageSleepHours7d)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(HealthSleepSummary.self, from: Data(#"{"updatedAt":"2026-01-01T08:00:00Z","lastSleepHours":7.5}"#.utf8))
        XCTAssertEqual(old.lastSleepHours, 7.5)
        XCTAssertNil(old.recentSleepHours)
    }
}
