import Foundation
#if os(iOS) && canImport(HealthKit)
import HealthKit
#endif

/// Recovery classification derived from Apple Health sleep, HRV, and resting heart rate.
public enum RecoveryState: String, Codable, Sendable {
    case peak = "Peak"
    case balanced = "Balanced"
    case restorative = "Restorative"
    case deepRecovery = "Deep Recovery"
}

/// Lightweight daily recovery & sleep summary used to tune Adaptive mode.
public struct HealthSleepSummary: Codable, Equatable, Sendable {
    public var lastSleepHours: Double?
    public var hrvMs: Double?
    public var restingHeartRate: Double?
    /// Asleep hours of up to the last 7 nights, oldest first. The vault's kpi view draws it as a trend.
    public var recentSleepHours: [Double]?
    /// Mean of `recentSleepHours`.
    public var averageSleepHours7d: Double?
    public var updatedAt: Date

    public init(
        lastSleepHours: Double? = nil,
        hrvMs: Double? = nil,
        restingHeartRate: Double? = nil,
        recentSleepHours: [Double]? = nil,
        updatedAt: Date = Date()
    ) {
        self.lastSleepHours = lastSleepHours
        self.hrvMs = hrvMs
        self.restingHeartRate = restingHeartRate
        self.recentSleepHours = recentSleepHours
        self.averageSleepHours7d = recentSleepHours.flatMap { $0.isEmpty ? nil : $0.reduce(0, +) / Double($0.count) }
        self.updatedAt = updatedAt
    }

    /// Returns a 0.65...1.15 energy scale factor: low sleep or low HRV softens pulse & brightness.
    public var adaptiveEnergyScale: Double {
        var scale = 1.0
        if let sleep = lastSleepHours {
            if sleep < 6.0 {
                scale -= 0.22
            } else if sleep < 7.0 {
                scale -= 0.10
            } else if sleep >= 8.0 {
                scale += 0.06
            }
        }
        if let hrv = hrvMs, hrv < 35 {
            scale -= 0.10
        } else if let hrv = hrvMs, hrv >= 65 {
            scale += 0.05
        }
        if let rhr = restingHeartRate, rhr > 72 {
            scale -= 0.06
        }
        return min(max(scale, 0.65), 1.15)
    }

    /// 0...100 readiness/recovery score combining sleep duration, HRV, and resting HR.
    public var recoveryScore: Int {
        var score = 74.0
        if let sleep = lastSleepHours {
            score += (min(max(sleep, 4.0), 9.0) - 7.0) * 10.0
        }
        if let hrv = hrvMs {
            score += min(max((hrv - 45.0) * 0.35, -16.0), 14.0)
        }
        if let rhr = restingHeartRate {
            score -= min(max((rhr - 60.0) * 0.5, -6.0), 12.0)
        }
        return Int(min(max(score.rounded(), 20), 100))
    }

    public var recoveryState: RecoveryState {
        switch recoveryScore {
        case 84...: .peak
        case 68..<84: .balanced
        case 50..<68: .restorative
        default: .deepRecovery
        }
    }

    /// Human-readable explanation of how health data is tuning the soundscape.
    public var adaptiveInsight: String {
        switch recoveryState {
        case .peak:
            if let sleep = lastSleepHours {
                return String(format: "%.1fh sleep · Peak readiness — crisp clarity & momentum", sleep)
            }
            return "Peak readiness — crisp clarity & momentum"
        case .balanced:
            if let sleep = lastSleepHours {
                return String(format: "%.1fh sleep · Balanced tone & steady focus", sleep)
            }
            return "Balanced tone & steady focus"
        case .restorative:
            if let sleep = lastSleepHours {
                return String(format: "%.1fh sleep · Softened pulse & warmer filter", sleep)
            }
            return "Restorative tuning — softened pulse & warmer filter"
        case .deepRecovery:
            return "Low recovery — gentle warmth & minimal stimulation"
        }
    }
}

#if os(iOS) && canImport(HealthKit)
/// Reads sleep stages, heart rate, HRV and resting heart rate from Apple Health, and logs Mindful Minutes.
@MainActor
public final class HealthKitSleepReader {
    private let store = HKHealthStore()

    public init() {}

    public var isAvailable: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    public func requestAuthorization() async throws {
        guard isAvailable else { return }
        let read: Set<HKObjectType> = [
            HKCategoryType(.sleepAnalysis),
            HKQuantityType(.heartRate),
            HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.restingHeartRate)
        ]
        let share: Set<HKSampleType> = [
            HKCategoryType(.mindfulSession)
        ]
        try await store.requestAuthorization(toShare: share, read: read)
    }

    public func saveMindfulSession(start: Date, end: Date) async {
        guard isAvailable, end > start.addingTimeInterval(30) else { return }
        let type = HKCategoryType(.mindfulSession)
        guard store.authorizationStatus(for: type) == .sharingAuthorized else { return }
        let sample = HKCategorySample(
            type: type,
            value: HKCategoryValue.notApplicable.rawValue,
            start: start,
            end: end
        )
        try? await store.save(sample)
    }

    /// Sleep samples of the last `days` nights, from noon of the day before the first night.
    public func segments(days: Int) async -> [SleepSegment] {
        let now = Date()
        let from = Calendar.current.date(byAdding: .hour, value: -(24 * days + 12), to: now) ?? now
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis),
                                         predicate: HKQuery.predicateForSamples(withStart: from, end: now))],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        let samples = (try? await descriptor.result(for: store)) ?? []
        return samples.compactMap { sample in
            guard let stage = Self.stage(sample.value) else { return nil }
            return SleepSegment(
                source: sample.sourceRevision.source.bundleIdentifier,
                stage: stage,
                start: sample.startDate,
                end: sample.endDate
            )
        }
    }

    /// One session per night, oldest first (`SleepNights`).
    public func nights(days: Int = 30) async -> [SleepSession] {
        SleepNights.nights(await segments(days: days))
    }

    public func heartRates(from: Date, to: Date) async -> [(date: Date, bpm: Double)] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(.heartRate),
                                         predicate: HKQuery.predicateForSamples(withStart: from, end: to))],
            sortDescriptors: [SortDescriptor(\.endDate)]
        )
        let unit = HKUnit.count().unitDivided(by: .minute())
        return ((try? await descriptor.result(for: store)) ?? []).map { ($0.endDate, $0.quantity.doubleValue(for: unit)) }
    }

    public func fetchLatestSummary() async -> HealthSleepSummary {
        guard isAvailable else { return HealthSleepSummary() }
        let recent = await nights(days: 8).suffix(7).map { $0.asleepSeconds / 3600 }
        async let hrv = latest(.heartRateVariabilitySDNN, unit: .secondUnit(with: .milli))
        async let rhr = latest(.restingHeartRate, unit: .count().unitDivided(by: .minute()))
        return HealthSleepSummary(
            lastSleepHours: recent.last,
            hrvMs: await hrv,
            restingHeartRate: await rhr,
            recentSleepHours: recent.isEmpty ? nil : Array(recent),
            updatedAt: Date()
        )
    }

    private func latest(_ id: HKQuantityTypeIdentifier, unit: HKUnit) async -> Double? {
        let from = Calendar.current.date(byAdding: .day, value: -3, to: Date())
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: HKQuantityType(id),
                                         predicate: HKQuery.predicateForSamples(withStart: from, end: nil))],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
            limit: 1
        )
        return try? await descriptor.result(for: store).first?.quantity.doubleValue(for: unit)
    }

    private static func stage(_ value: Int) -> SleepStage? {
        switch HKCategoryValueSleepAnalysis(rawValue: value) {
        case .inBed: .inBed
        case .awake: .awake
        case .asleepCore: .core
        case .asleepDeep: .deep
        case .asleepREM: .rem
        case .asleepUnspecified: .asleep
        default: nil
        }
    }
}
#endif
