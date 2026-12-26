import Foundation

/// What the Watch saw on the nights the app ran. The app's bedtime is the tap on Start Night,
/// which is not the Watch's "in bed", so the latency the plan needs is measured from that tap.
public enum NightCalibration {
    /// The Watch night that covers a logged night: the one with the most overlap.
    static func session(for record: NightRecord, in nights: [SleepSession]) -> SleepSession? {
        let end = record.wake ?? record.stoppedAt
        return nights
            .map { ($0, min($0.end, end).timeIntervalSince(max($0.start, record.bedtime))) }
            .filter { $0.1 > 3600 }
            .max { $0.1 < $1.1 }?.0
    }

    static func stage(at date: Date, in session: SleepSession) -> SleepStage? {
        // Overlapping samples exist (in bed spans the night); the most specific one wins.
        let covering = session.segments.filter { $0.start <= date && date < $0.end }
        return covering.first { $0.stage != .inBed && $0.stage != .asleep }?.stage
            ?? covering.first { $0.stage == .asleep }?.stage
            ?? covering.first?.stage
    }

    /// Adds the Watch onset and the Watch stage at the wake time to each logged night.
    public static func annotate(_ records: [NightRecord], with nights: [SleepSession]) -> [NightRecord] {
        records.map { record in
            guard let session = session(for: record, in: nights) else { return record }
            var out = record
            out.watchOnset = session.onset
            if let wake = record.wake { out.stageAtWake = stage(at: wake, in: session) }
            return out
        }
    }

    /// The Watch listens for 28 minutes and starts from the 20 minutes before.
    static let heartWindow: TimeInterval = 50 * 60

    /// Adds the heart rate rise at the wake from Apple Health, when the Watch did not deliver it during the night.
    static func annotate(_ record: NightRecord, heart samples: [(date: Date, bpm: Double)]) -> NightRecord {
        guard record.needsHeartRise, let wake = record.wake,
              let rise = HeartTrend.riseDelta(samples.filter { $0.date <= wake }, now: wake), rise > 0 else { return record }
        var out = record
        out.wakeHeartRateRiseBpm = rise
        return out
    }

    /// Median minutes from Start Night to the Watch onset; nil below three nights.
    public static func latencyFromStart(_ records: [NightRecord]) -> Double? {
        let values = records.compactMap { r -> Double? in
            guard let onset = r.watchOnset else { return nil }
            let minutes = onset.timeIntervalSince(r.bedtime) / 60
            return (0...120).contains(minutes) ? minutes : nil
        }
        return values.count >= 3 ? SleepProfile.median(values) : nil
    }

    /// Minimum rated overnight records with telemetry required before overriding a default threshold.
    public static let minimumTelemetryNights = 4

    /// Whether waking early on movement feels better than waiting for the predicted cycle end.
    /// Nil until four rated mornings of each kind exist. A difference under half a step on the
    /// three-step scale counts as no difference, so the early wake stays on (my rule, untested).
    public static func earlyWakeHelps(_ records: [NightRecord]) -> Bool? {
        func mean(_ match: (WakeReason) -> Bool) -> Double? {
            let scores = records.filter { $0.reason.map(match) ?? false }.compactMap { $0.feeling?.score }
            return scores.count >= 4 ? scores.reduce(0, +) / Double(scores.count) : nil
        }
        guard let early = mean(\.isEarly), let predicted = mean({ $0 == .cycleEnd }) else { return nil }
        return early > predicted - 0.5
    }

    /// Calibrates motion restlessness (`activeEpochJolts`, `joltThreshold`) and Watch heart-rate
    /// rise (`heartRateRiseBpm`) thresholds from rated overnight logs with telemetry. Falls back
    /// cleanly to `WakeThresholds.default` whenever a channel has fewer than `minimumTelemetryNights`.
    public static func wakeThresholds(from records: [NightRecord]) -> WakeThresholds {
        let ratedOvernights = records.filter { $0.sessionKind == .overnight && $0.feeling != nil }

        let (activeEpoch, joltThreshold, motionCalibrated) = calibrateMotion(from: ratedOvernights)
        let (hrRise, hrCalibrated) = calibrateHeartRate(from: ratedOvernights)

        return WakeThresholds(
            activeEpochJolts: activeEpoch,
            joltThreshold: joltThreshold,
            heartRateRiseBpm: hrRise,
            isCalibrated: motionCalibrated || hrCalibrated
        )
    }

    private static func calibrateMotion(from records: [NightRecord]) -> (UInt16, Double, Bool) {
        let telemetry: [(record: NightRecord, score: Double, baseline: Double)] = records.compactMap { record in
            guard let wake = record.wake,
                  record.movement.epochs.contains(where: { $0 > 0 }),
                  let score = record.movement.wakeRestlessnessScore(at: wake) else {
                return nil
            }
            let baseline = record.movement.quietBaselineJolts() ?? 0
            return (record, Double(score), baseline)
        }
        guard telemetry.count >= minimumTelemetryNights else {
            return (MovementLog.activeEpoch, MovementLog.joltThreshold, false)
        }

        let falsePositives = telemetry
            .filter { $0.record.reason == .movementAtCycleEnd && ($0.record.feeling == .groggy || $0.record.stageAtWake == .deep) }
            .map(\.score)
            .filter { $0 > 0 }
        let goodWakes = telemetry
            .filter { $0.record.feeling == .fresh || ($0.record.feeling == .okay && $0.record.stageAtWake != .deep) }
            .map(\.score)
            .filter { $0 > 0 }

        let rawEpoch: Double
        if !falsePositives.isEmpty, !goodWakes.isEmpty {
            let fpMed = SleepProfile.median(falsePositives)
            let goodMed = SleepProfile.median(goodWakes)
            if goodMed > fpMed {
                rawEpoch = max(ceil(fpMed) + 1.0, ((fpMed + goodMed) / 2.0).rounded())
            } else {
                rawEpoch = ceil(fpMed) + 1.0
            }
        } else if !falsePositives.isEmpty {
            rawEpoch = ceil(SleepProfile.median(falsePositives)) + 1.0
        } else if !goodWakes.isEmpty {
            rawEpoch = SleepProfile.median(goodWakes).rounded()
        } else {
            return (MovementLog.activeEpoch, MovementLog.joltThreshold, false)
        }

        let noiseFloor = SleepProfile.median(telemetry.map(\.baseline))
        let floored = max(rawEpoch, ceil(noiseFloor) + 1.0)
        let clampedEpoch = UInt16(min(max(Int(floored.rounded()), 2), 12))
        let scale = sqrt(Double(clampedEpoch) / Double(MovementLog.activeEpoch))
        let calibratedJolt = min(max((MovementLog.joltThreshold * scale * 1000.0).rounded() / 1000.0, 0.012), 0.045)
        return (clampedEpoch, calibratedJolt, true)
    }

    private static func calibrateHeartRate(from records: [NightRecord]) -> (Double, Bool) {
        let telemetry: [(record: NightRecord, rise: Double)] = records.compactMap { record in
            guard let rise = record.wakeHeartRateRiseBpm, rise.isFinite, rise > 0 else { return nil }
            return (record, rise)
        }
        guard telemetry.count >= minimumTelemetryNights else {
            return (HeartTrend.rise, false)
        }

        let falsePositives = telemetry
            .filter { $0.record.reason == .wristAtCycleEnd && ($0.record.feeling == .groggy || $0.record.stageAtWake == .deep) }
            .map(\.rise)
        let goodWakes = telemetry
            .filter { $0.record.feeling == .fresh || ($0.record.feeling == .okay && $0.record.stageAtWake != .deep) }
            .map(\.rise)

        let rawRise: Double
        if !falsePositives.isEmpty, !goodWakes.isEmpty {
            let fpMed = SleepProfile.median(falsePositives)
            let goodMed = SleepProfile.median(goodWakes)
            rawRise = goodMed > fpMed ? (fpMed + goodMed) / 2.0 : (fpMed + 1.5)
        } else if !falsePositives.isEmpty {
            rawRise = SleepProfile.median(falsePositives) + 1.5
        } else if !goodWakes.isEmpty {
            rawRise = SleepProfile.median(goodWakes)
        } else {
            return (HeartTrend.rise, false)
        }

        let rounded = (rawRise * 2.0).rounded() / 2.0
        return (min(max(rounded, 3.0), 12.0), true)
    }
}
