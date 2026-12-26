import XCTest
@testable import SleepCore
@testable import SoundscapeKit

final class WakeThresholdCalibrationTests: XCTestCase {
    private let night0 = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 23))!

    private func makeRecord(
        dayOffset: Int,
        quietJolts: UInt16 = 0,
        wakeJolts: UInt16,
        reason: WakeReason,
        feeling: WakeFeeling?,
        stageAtWake: SleepStage? = nil,
        hrRiseBpm: Double? = nil,
        kind: SleepSessionKind = .overnight
    ) -> NightRecord {
        let start = night0.addingTimeInterval(Double(dayOffset) * 86_400)
        var movement = MovementLog(start: start)
        for _ in 0..<5 { movement.append(max(wakeJolts, 4)) } // settling
        for _ in 0..<400 { movement.append(quietJolts) }     // sleep
        movement.append(wakeJolts)
        movement.append(wakeJolts)
        movement.append(quietJolts)
        let wake = start.addingTimeInterval(Double(movement.epochs.count) * 60)

        var record = NightRecord(
            bedtime: start,
            onset: start.addingTimeInterval(15 * 60),
            windowStart: wake.addingTimeInterval(-20 * 60),
            windowEnd: wake.addingTimeInterval(10 * 60),
            cycleMinutes: 90,
            plannedWake: wake.addingTimeInterval(5 * 60),
            wake: wake,
            reason: reason,
            stoppedAt: wake.addingTimeInterval(180),
            sound: .warmRain,
            movement: movement,
            kind: kind
        )
        record.feeling = feeling
        record.stageAtWake = stageAtWake
        record.wakeHeartRateRiseBpm = hrRiseBpm
        return record
    }

    func testSparseHistoryFallsBackToDefaults() {
        XCTAssertEqual(NightCalibration.wakeThresholds(from: []), .default)

        let threeNights = (0..<3).map {
            makeRecord(dayOffset: $0, wakeJolts: 8, reason: .movementAtCycleEnd, feeling: .fresh, hrRiseBpm: 9.0)
        }
        let thresholds = NightCalibration.wakeThresholds(from: threeNights)
        XCTAssertEqual(thresholds, .default)
        XCTAssertEqual(thresholds.activeEpochJolts, MovementLog.activeEpoch)
        XCTAssertEqual(thresholds.joltThreshold, MovementLog.joltThreshold, accuracy: 0.0001)
        XCTAssertEqual(thresholds.heartRateRiseBpm, HeartTrend.rise, accuracy: 0.0001)
        XCTAssertFalse(thresholds.isCalibrated)
    }

    func testMotionCalibrationRaisesThresholdAfterGroggyEarlyWakes() {
        let records = [
            makeRecord(dayOffset: 0, quietJolts: 0, wakeJolts: 4, reason: .movementAtCycleEnd, feeling: .groggy, stageAtWake: .deep),
            makeRecord(dayOffset: 1, quietJolts: 0, wakeJolts: 4, reason: .movementAtCycleEnd, feeling: .groggy),
            makeRecord(dayOffset: 2, quietJolts: 0, wakeJolts: 5, reason: .movementAtCycleEnd, feeling: .groggy),
            makeRecord(dayOffset: 3, quietJolts: 0, wakeJolts: 8, reason: .movementAtCycleEnd, feeling: .fresh, stageAtWake: .core),
            makeRecord(dayOffset: 4, quietJolts: 0, wakeJolts: 8, reason: .movementAtCycleEnd, feeling: .fresh, stageAtWake: .rem)
        ]

        let calibrated = NightCalibration.wakeThresholds(from: records)
        XCTAssertTrue(calibrated.isCalibrated)
        XCTAssertGreaterThan(calibrated.activeEpochJolts, 4)
        XCTAssertLessThanOrEqual(calibrated.activeEpochJolts, 8)
        XCTAssertGreaterThan(calibrated.joltThreshold, MovementLog.joltThreshold)
        // No HR telemetry was logged, so HR keeps its default +6 bpm.
        XCTAssertEqual(calibrated.heartRateRiseBpm, HeartTrend.rise, accuracy: 0.001)

        var lightStir = MovementLog(start: night0)
        lightStir.append(4); lightStir.append(4); lightStir.append(0)
        XCTAssertTrue(lightStir.restless, "Default threshold would have fired on 4 jolts")
        XCTAssertFalse(lightStir.isRestless(activeEpoch: calibrated.activeEpochJolts), "Calibrated threshold rejects minor stir")

        var realWake = MovementLog(start: night0)
        realWake.append(8); realWake.append(8); realWake.append(1)
        XCTAssertTrue(realWake.isRestless(activeEpoch: calibrated.activeEpochJolts))
    }

    func testMotionCalibrationAdaptsDownOnQuietMattressWithFreshWakes() {
        let records = (0..<5).map {
            makeRecord(dayOffset: $0, quietJolts: 0, wakeJolts: 2, reason: .cycleEnd, feeling: .fresh, stageAtWake: .rem)
        }
        let calibrated = NightCalibration.wakeThresholds(from: records)
        XCTAssertTrue(calibrated.isCalibrated)
        XCTAssertEqual(calibrated.activeEpochJolts, 2)
        XCTAssertLessThan(calibrated.joltThreshold, MovementLog.joltThreshold)
    }

    func testHeartRateRiseCalibrationAdjustsUpAndDownFromTelemetry() {
        let falsePositiveNights = [
            makeRecord(dayOffset: 0, wakeJolts: 0, reason: .wristAtCycleEnd, feeling: .groggy, stageAtWake: .deep, hrRiseBpm: 6.0),
            makeRecord(dayOffset: 1, wakeJolts: 0, reason: .wristAtCycleEnd, feeling: .groggy, hrRiseBpm: 6.5),
            makeRecord(dayOffset: 2, wakeJolts: 0, reason: .wristAtCycleEnd, feeling: .groggy, hrRiseBpm: 7.0),
            makeRecord(dayOffset: 3, wakeJolts: 0, reason: .wristAtCycleEnd, feeling: .fresh, hrRiseBpm: 10.0),
            makeRecord(dayOffset: 4, wakeJolts: 0, reason: .wristAtCycleEnd, feeling: .fresh, hrRiseBpm: 10.5)
        ]

        let raised = NightCalibration.wakeThresholds(from: falsePositiveNights)
        XCTAssertTrue(raised.isCalibrated)
        XCTAssertGreaterThan(raised.heartRateRiseBpm, 7.0)
        XCTAssertLessThanOrEqual(raised.heartRateRiseBpm, 10.0)

        let now = night0.addingTimeInterval(3600)
        let mildRise: [(date: Date, bpm: Double)] = [
            (now.addingTimeInterval(-600), 54),
            (now.addingTimeInterval(-480), 55),
            (now.addingTimeInterval(-360), 54),
            (now.addingTimeInterval(-60), 60.5) // +6.5 bpm
        ]
        XCTAssertTrue(HeartTrend.rising(mildRise, now: now), "Default +6 bpm would trigger")
        XCTAssertFalse(HeartTrend.rising(mildRise, now: now, rise: raised.heartRateRiseBpm), "Calibrated threshold filters false positive")

        let strongRise = Array(mildRise.dropLast()) + [(now.addingTimeInterval(-60), 64.5)] // +10.5 bpm
        XCTAssertTrue(HeartTrend.rising(strongRise, now: now, rise: raised.heartRateRiseBpm))

        let subtleFreshNights = (0..<5).map {
            makeRecord(dayOffset: $0, wakeJolts: 0, reason: .cycleEnd, feeling: .fresh, hrRiseBpm: 4.5)
        }
        let lowered = NightCalibration.wakeThresholds(from: subtleFreshNights)
        XCTAssertTrue(lowered.isCalibrated)
        XCTAssertEqual(lowered.heartRateRiseBpm, 4.5, accuracy: 0.01)
    }

    @MainActor
    func testSleepCycleControllerWiresCalibratedThresholdsIntoWakeEvaluationAndWristNight() throws {
        let suiteName = "wake-calibration-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }

        let logURL = FileManager.default.temporaryDirectory.appending(path: "wake-cal-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: logURL) }

        let history = [
            makeRecord(dayOffset: 0, wakeJolts: 4, reason: .movementAtCycleEnd, feeling: .groggy, hrRiseBpm: 6.0),
            makeRecord(dayOffset: 1, wakeJolts: 4, reason: .movementAtCycleEnd, feeling: .groggy, hrRiseBpm: 6.5),
            makeRecord(dayOffset: 2, wakeJolts: 4, reason: .wristAtCycleEnd, feeling: .groggy, hrRiseBpm: 6.5),
            makeRecord(dayOffset: 3, wakeJolts: 8, reason: .cycleEnd, feeling: .fresh, hrRiseBpm: 10.5),
            makeRecord(dayOffset: 4, wakeJolts: 8, reason: .cycleEnd, feeling: .fresh, hrRiseBpm: 10.5)
        ]
        try NightLogStore(fileURL: logURL).save(history)

        let controller = SleepCycleController(logStore: NightLogStore(fileURL: logURL), defaults: defaults)
        XCTAssertTrue(controller.wakeThresholds.isCalibrated)
        XCTAssertGreaterThan(controller.wakeThresholds.activeEpochJolts, 4)
        XCTAssertGreaterThan(controller.wakeThresholds.heartRateRiseBpm, 7.0)

        var publishedNights: [WristNight?] = []
        controller.onNightChange = { publishedNights.append($0) }

        let player = SoundscapePlayer.isolated(defaults: defaults)
        // Standard profile: 15m onset + 5 * 90m = 7h45m -> target = 06:45; set wake window 06:30..07:00.
        controller.wakeHour = 7
        controller.wakeMinute = 0
        controller.windowMinutes = 30
        controller.startNight(player: player, now: night0)

        let emitted = try XCTUnwrap(publishedNights.compactMap { $0 }.last)
        XCTAssertEqual(emitted.effectiveThresholds, controller.wakeThresholds)
        let roundTripped = try XCTUnwrap(WristNight.decode(emitted.encoded()))
        XCTAssertEqual(roundTripped.effectiveThresholds, controller.wakeThresholds)

        // Feed baseline Watch HR samples, then a +6.5 bpm mild rise inside the early tolerance window.
        let plan = try XCTUnwrap(controller.plan)
        let probe = plan.target.addingTimeInterval(-5 * 60)
        controller.recordHeartRateSample(54, at: probe.addingTimeInterval(-600))
        controller.recordHeartRateSample(55, at: probe.addingTimeInterval(-480))
        controller.recordHeartRateSample(54, at: probe.addingTimeInterval(-360))
        controller.recordHeartRateSample(60.5, at: probe.addingTimeInterval(-30)) // +6.5 bpm

        controller.tick(player: player, now: probe)
        XCTAssertNotEqual(controller.phase, .waking, "Calibrated HR threshold should ignore +6.5 bpm fluctuation")

        // Now feed a genuine +10.5 bpm rise: early wrist wake should trigger.
        controller.recordHeartRateSample(68.5, at: probe.addingTimeInterval(30))
        controller.tick(player: player, now: probe.addingTimeInterval(60))
        XCTAssertEqual(controller.phase, .waking)
        XCTAssertEqual(controller.wakeReason, .wristAtCycleEnd)

        controller.stop(player: player, now: probe.addingTimeInterval(120))
        XCTAssertNotNil(controller.lastNight?.wakeHeartRateRiseBpm)
    }

    func testHeartReadingsKeepTheirTimesOverTheLink() {
        let samples = [(date: night0, bpm: 54.0), (date: night0.addingTimeInterval(7.5), bpm: 61.5)]
        let back = WristLink.unpackHeart(WristLink.packHeart(samples))
        XCTAssertEqual(back.map(\.date), samples.map(\.date))
        XCTAssertEqual(back.map(\.bpm), samples.map(\.bpm))
        XCTAssertTrue(WristLink.unpackHeart(nil).isEmpty)
        XCTAssertTrue(WristLink.unpackHeart([Double]()).isEmpty)
        XCTAssertEqual(WristLink.unpackHeart([1.0, 60.0, 2.0]).count, 1, "A cut message loses only its last reading")
    }

    func testHealthFillsAMissingHeartRiseOnly() throws {
        let record = makeRecord(dayOffset: 0, wakeJolts: 0, reason: .cycleEnd, feeling: .fresh)
        let wake = try XCTUnwrap(record.wake)
        let samples: [(date: Date, bpm: Double)] = [
            (wake.addingTimeInterval(-1500), 54), (wake.addingTimeInterval(-1200), 55), (wake.addingTimeInterval(-900), 54),
            (wake.addingTimeInterval(-60), 62), (wake.addingTimeInterval(60), 90) // up and moving, after the wake
        ]
        XCTAssertEqual(NightCalibration.annotate(record, heart: samples).wakeHeartRateRiseBpm ?? 0, 8, accuracy: 0.01)
        XCTAssertNil(NightCalibration.annotate(record, heart: []).wakeHeartRateRiseBpm)
        let live = makeRecord(dayOffset: 1, wakeJolts: 0, reason: .cycleEnd, feeling: .fresh, hrRiseBpm: 5)
        XCTAssertEqual(NightCalibration.annotate(live, heart: samples).wakeHeartRateRiseBpm, 5)
    }

    @MainActor
    func testARepeatedReadingCountsOnce() throws {
        let controller = SleepCycleController.isolated(), player = SoundscapePlayer.isolated()
        controller.startNight(player: player, now: night0)
        let probe = try XCTUnwrap(controller.plan).target.addingTimeInterval(-5 * 60)
        // One old reading, sent three times, is not a baseline.
        for _ in 0..<3 { controller.recordHeartRateSample(54, at: probe.addingTimeInterval(-600)) }
        controller.recordHeartRateSample(75, at: probe.addingTimeInterval(-30))
        controller.tick(player: player, now: probe)
        XCTAssertNotEqual(controller.phase, .waking)
        controller.stop(player: player, now: probe)
    }
}
