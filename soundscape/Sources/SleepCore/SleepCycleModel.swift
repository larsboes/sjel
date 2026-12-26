import Foundation

// Pure sleep-cycle maths: no HealthKit, no CoreMotion, so every rule here runs in `swift test`.
//
// Pipeline: Apple Health samples → one session per night (`SleepNights`) → personal cycle length
// and sleep-onset latency (`SleepProfile`) → the cycle end to aim for inside the wake window
// (`WakePlan`) → live correction from phone movement during the night (`MovementLog`, `WakeRule`).

public enum SleepStage: String, Codable, Sendable {
    case inBed, awake, core, deep, rem, asleep

    public var isAsleep: Bool { self == .core || self == .deep || self == .rem || self == .asleep }
}

public struct SleepSegment: Codable, Equatable, Sendable {
    public let source: String
    public let stage: SleepStage
    public let start: Date
    public let end: Date

    public init(source: String, stage: SleepStage, start: Date, end: Date) {
        self.source = source
        self.stage = stage
        self.start = start
        self.end = end
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

/// One sleep of one source: a night or a nap.
public struct SleepSession: Equatable, Sendable {
    public let source: String
    public let segments: [SleepSegment]

    public var start: Date { segments.first?.start ?? .distantPast }
    public var end: Date { segments.map(\.end).max() ?? .distantPast }
    public var onset: Date? { segments.first { $0.stage.isAsleep }?.start }
    public var asleepSeconds: TimeInterval { segments.filter { $0.stage.isAsleep }.reduce(0) { $0 + $1.duration } }
    public var hasStages: Bool { segments.contains { $0.stage == .rem || $0.stage == .deep || $0.stage == .core } }
}

/// The night rule of Sjel's health capability (archived Sjel, `crates/health/src/export.rs`:
/// https://github.com/larsboes/sjel-archive/blob/4d313984efd3f6aba1361827d5eeb0561bd1b2be/crates/health/src/export.rs,
/// `fold_sleep`): split each source at a 2-hour gap, give each session to the night its midpoint
/// falls in (a night starts 4 h before midnight and lasts 16 h), and keep the session with the most
/// sleep. A Watch and an iPhone that both log the same night are therefore never counted twice.
public enum SleepNights {
    static let sessionGap: TimeInterval = 2 * 3600
    static let nightStartsBeforeMidnight: TimeInterval = 4 * 3600
    static let nightWindow: TimeInterval = 16 * 3600

    public static func sessions(_ segments: [SleepSegment]) -> [SleepSession] {
        let bySource = Dictionary(grouping: segments, by: \.source)
        var out: [SleepSession] = []
        for (source, list) in bySource {
            var current: [SleepSegment] = []
            var currentEnd = Date.distantPast
            for segment in list.sorted(by: { $0.start < $1.start }) {
                if !current.isEmpty && segment.start.timeIntervalSince(currentEnd) > sessionGap {
                    out.append(SleepSession(source: source, segments: current))
                    current = []
                }
                current.append(segment)
                currentEnd = max(currentEnd, segment.end)
            }
            if !current.isEmpty { out.append(SleepSession(source: source, segments: current)) }
        }
        return out
    }

    /// The main sleep per night, oldest first. Naps and duplicate sources are dropped.
    public static func nights(_ segments: [SleepSegment], calendar: Calendar = .current) -> [SleepSession] {
        var best: [Date: SleepSession] = [:]
        for session in sessions(segments) where session.asleepSeconds > 0 {
            guard let day = nightOf(session, calendar: calendar) else { continue }
            if let kept = best[day], kept.asleepSeconds >= session.asleepSeconds { continue }
            best[day] = session
        }
        return best.keys.sorted().compactMap { best[$0] }
    }

    static func nightOf(_ session: SleepSession, calendar: Calendar) -> Date? {
        let start = session.onset ?? session.start
        let mid = start.addingTimeInterval(session.end.timeIntervalSince(start) / 2)
        let shifted = mid.addingTimeInterval(nightStartsBeforeMidnight)
        let day = calendar.startOfDay(for: shifted)
        return shifted.timeIntervalSince(day) <= nightWindow ? day : nil
    }
}

/// How long my cycles are and how long I take to fall asleep.
public struct SleepProfile: Codable, Equatable, Sendable {
    public static let standard = SleepProfile(cycleMinutes: 90, latencyMinutes: 15, cyclesMeasured: 0, nights: 0)

    public var cycleMinutes: Double
    public var latencyMinutes: Double
    /// Number of cycle lengths the median comes from; 0 means the 90-minute default.
    public var cyclesMeasured: Int
    public var nights: Int

    public init(cycleMinutes: Double, latencyMinutes: Double, cyclesMeasured: Int, nights: Int) {
        self.cycleMinutes = cycleMinutes
        self.latencyMinutes = latencyMinutes
        self.cyclesMeasured = cyclesMeasured
        self.nights = nights
    }

    public var isPersonal: Bool { cyclesMeasured >= Self.minimumCycles }

    static let minimumCycles = 8
    /// REM samples closer than this belong to one REM episode.
    static let remMergeGap: TimeInterval = 15 * 60
    /// Cycle lengths outside this range are a missed or split REM episode, not a cycle.
    static let plausibleCycle: ClosedRange<Double> = 60...130

    /// A cycle ends where its REM episode ends (Carskadon & Dement, *Normal Human Sleep*, in
    /// Principles and Practice of Sleep Medicine). The first cycle runs from sleep onset to the end
    /// of the first REM episode; each later one from one REM end to the next. The median over all
    /// nights is my cycle length. Watch stages are estimates, so the median and the plausibility
    /// range carry the weight, not any single night.
    public static func estimate(from nights: [SleepSession], fallback: SleepProfile = .standard) -> SleepProfile {
        var cycles: [Double] = []
        var latencies: [Double] = []
        var used = 0
        for night in nights where night.hasStages {
            guard let onset = night.onset else { continue }
            used += 1
            var previous = onset
            for remEnd in remEpisodeEnds(night.segments) where remEnd > onset {
                let minutes = remEnd.timeIntervalSince(previous) / 60
                if plausibleCycle.contains(minutes) { cycles.append(minutes) }
                previous = remEnd
            }
            // Latency is only measurable when the session starts with time in bed or awake.
            let latency = onset.timeIntervalSince(night.start) / 60
            if latency > 0, latency <= 90 { latencies.append(latency) }
        }
        let cycle = cycles.count >= minimumCycles ? min(max(median(cycles), 75), 110) : fallback.cycleMinutes
        let latency = latencies.count >= 3 ? median(latencies) : fallback.latencyMinutes
        return SleepProfile(
            cycleMinutes: cycle,
            latencyMinutes: latency,
            cyclesMeasured: cycles.count >= minimumCycles ? cycles.count : 0,
            nights: used
        )
    }

    static func remEpisodeEnds(_ segments: [SleepSegment]) -> [Date] {
        var ends: [Date] = []
        var episodeEnd: Date?
        for segment in segments.filter({ $0.stage == .rem }).sorted(by: { $0.start < $1.start }) {
            if let end = episodeEnd, segment.start.timeIntervalSince(end) <= remMergeGap {
                episodeEnd = max(end, segment.end)
            } else {
                if let end = episodeEnd { ends.append(end) }
                episodeEnd = segment.end
            }
        }
        if let end = episodeEnd { ends.append(end) }
        return ends
    }

    public static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}

/// Where the cycle ends fall tonight, and which one to wake at.
public struct WakePlan: Codable, Equatable, Sendable {
    public let onset: Date
    public let cycleMinutes: Double
    public let windowStart: Date
    public let windowEnd: Date
    /// Every cycle end from onset up to the window end.
    public let cycleEnds: [Date]
    public let target: Date
    /// A fixed wake at the opening of a critical window. Older plans have no fixed start.
    public let fixedStart: Date?
    /// 1-based number of the cycle that ends at `target`; nil for a fixed start or no cycle in the window.
    public let targetCycle: Int?

    public init(onset: Date, cycleMinutes: Double, windowStart: Date, windowEnd: Date, startsAtOpening: Bool = false) {
        self.onset = onset
        self.cycleMinutes = cycleMinutes
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        let step = cycleMinutes * 60
        var ends: [Date] = []
        var k = 1
        while true {
            let end = onset.addingTimeInterval(Double(k) * step)
            if end > windowEnd { break }
            ends.append(end)
            k += 1
        }
        self.cycleEnds = ends
        let fixedStart = startsAtOpening ? windowStart : nil
        self.fixedStart = fixedStart
        if let fixedStart {
            target = fixedStart
            targetCycle = nil
        } else if let index = ends.lastIndex(where: { $0 >= windowStart }) {
            target = ends[index]
            targetCycle = index + 1
        } else {
            target = windowEnd
            targetCycle = nil
        }
    }

    /// Bedtimes for a given number of full cycles before the latest wake time.
    public static func bedtimes(wakeBy: Date, profile: SleepProfile, cycles: [Int] = [6, 5, 4]) -> [(cycles: Int, bedtime: Date)] {
        cycles.map { n in
            (n, wakeBy.addingTimeInterval(-(Double(n) * profile.cycleMinutes + profile.latencyMinutes) * 60))
        }
    }
}

/// Calibrated restlessness thresholds for phone motion and Watch heart-rate trend.
public struct WakeThresholds: Codable, Equatable, Sendable {
    public static let `default` = WakeThresholds(
        activeEpochJolts: MovementLog.activeEpoch,
        joltThreshold: MovementLog.joltThreshold,
        heartRateRiseBpm: HeartTrend.rise,
        isCalibrated: false
    )

    public var activeEpochJolts: UInt16
    public var joltThreshold: Double
    public var heartRateRiseBpm: Double
    public var isCalibrated: Bool

    public init(
        activeEpochJolts: UInt16 = MovementLog.activeEpoch,
        joltThreshold: Double = MovementLog.joltThreshold,
        heartRateRiseBpm: Double = HeartTrend.rise,
        isCalibrated: Bool = false
    ) {
        self.activeEpochJolts = min(max(activeEpochJolts, 1), 20)
        self.joltThreshold = min(max(joltThreshold, 0.008), 0.08)
        self.heartRateRiseBpm = min(max(heartRateRiseBpm, 3.0), 12.0)
        self.isCalibrated = isCalibrated
    }

    private enum CodingKeys: String, CodingKey {
        case activeEpochJolts, joltThreshold, heartRateRiseBpm, isCalibrated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            activeEpochJolts: try c.decodeIfPresent(UInt16.self, forKey: .activeEpochJolts) ?? MovementLog.activeEpoch,
            joltThreshold: try c.decodeIfPresent(Double.self, forKey: .joltThreshold) ?? MovementLog.joltThreshold,
            heartRateRiseBpm: try c.decodeIfPresent(Double.self, forKey: .heartRateRiseBpm) ?? HeartTrend.rise,
            isCalibrated: try c.decodeIfPresent(Bool.self, forKey: .isCalibrated) ?? false
        )
    }
}

/// Phone movement per minute through the night. Each value is the number of accelerometer samples
/// in that minute whose change exceeded the jolt threshold.
public struct MovementLog: Codable, Equatable, Sendable {
    public static let joltThreshold = 0.02 // g between two 10 Hz samples; fallback before calibration
    public static let activeEpoch: UInt16 = 3 // jolts per minute that count as moving; fallback before calibration

    public let start: Date
    public private(set) var epochs: [UInt16] = []

    public init(start: Date) { self.start = start }

    public mutating func append(_ jolts: UInt16) { epochs.append(jolts) }

    public var hasSignal: Bool { hasSignal(activeEpoch: Self.activeEpoch) }

    public func hasSignal(activeEpoch: UInt16) -> Bool {
        epochs.contains { $0 >= activeEpoch }
    }

    func isActive(_ i: Int, activeEpoch: UInt16 = Self.activeEpoch) -> Bool {
        epochs[i] >= activeEpoch
    }

    /// Sleep onset seen from the bed: the start of the first 15 quiet minutes after the last
    /// waking bout (8 or more active minutes out of 12). Nil while the phone has seen no movement
    /// at all (it may be on the nightstand), or before 15 quiet minutes have passed.
    public func onset(quietMinutes: Int = 15, activeEpoch: UInt16 = Self.activeEpoch) -> Date? {
        guard hasSignal(activeEpoch: activeEpoch) else { return nil }
        var from = 0
        if epochs.count >= 12 {
            for i in 0...(epochs.count - 12) {
                let window = i..<(i + 12)
                if window.filter({ isActive($0, activeEpoch: activeEpoch) }).count >= 8,
                   let last = window.last(where: { isActive($0, activeEpoch: activeEpoch) }) {
                    from = max(from, last + 1)
                }
            }
        }
        var run = 0
        var i = from
        while i < epochs.count {
            run = isActive(i, activeEpoch: activeEpoch) ? 0 : run + 1
            if run == quietMinutes {
                return start.addingTimeInterval(Double(i - quietMinutes + 1) * 60)
            }
            i += 1
        }
        return nil
    }

    /// Light sleep now: movement in at least 2 of the last 3 minutes.
    public var restless: Bool { isRestless(activeEpoch: Self.activeEpoch) }

    /// Light sleep now using a calibrated active-epoch jolt threshold.
    public func isRestless(activeEpoch: UInt16 = Self.activeEpoch) -> Bool {
        guard epochs.count >= 3 else { return false }
        return epochs.suffix(3).filter { $0 >= activeEpoch }.count >= 2
    }

    /// The 2nd-highest jolt count across the 3-minute window ending at `wake`: the exact threshold
    /// at which the 2-of-3 restlessness rule would classify that wake window as moving.
    public func wakeRestlessnessScore(at wake: Date) -> UInt16? {
        guard epochs.count >= 3 else { return nil }
        let rawEnd = Int(wake.timeIntervalSince(start) / 60)
        let end = min(epochs.count, max(3, rawEnd))
        let slice = epochs[(end - 3)..<end].sorted(by: >)
        return slice[1]
    }

    /// 75th-percentile jolt count during the middle sleep portion, representing the bed's quiet baseline.
    public func quietBaselineJolts() -> Double? {
        guard !epochs.isEmpty else { return nil }
        let body: ArraySlice<UInt16> = epochs.count >= 45
            ? epochs[15..<(epochs.count - 15)]
            : epochs[...]
        guard !body.isEmpty else { return nil }
        let sorted = body.sorted()
        let index = min(sorted.count - 1, (sorted.count * 3) / 4)
        return Double(sorted[index])
    }
}

public enum WakeReason: String, Codable, Sendable {
    case movementAtCycleEnd, wristAtCycleEnd, cycleEnd, deadline, napEnd, arrival, fixedStart

    /// Logs written before 2026-12-09 store `trainArrival`.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let reason = Self(rawValue: raw == "trainArrival" ? Self.arrival.rawValue : raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown wake reason \(raw)"))
        }
        self = reason
    }

    /// A wake before the predicted cycle end, from movement at the bed or the wrist.
    public var isEarly: Bool { self == .movementAtCycleEnd || self == .wristAtCycleEnd }

    public var label: String {
        switch self {
        case .movementAtCycleEnd: "Light sleep at a cycle end"
        case .wristAtCycleEnd: "Wrist: light sleep at a cycle end"
        case .cycleEnd: "Predicted cycle end"
        case .deadline: "Latest wake time"
        case .fixedStart: "Critical wake"
        case .napEnd: "Nap complete"
        case .arrival: "Arriving at your destination"
        }
    }
}

/// What kind of sleep session is running.
public enum SleepSessionKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case overnight
    case powerNap
    case cycleNap
    /// A fixed-length rest of 10 to 240 minutes: a train or plane leg, a long break.
    case timedNap

    /// Logs written before 2026-12-09 store `trainCommute`.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let kind = Self(rawValue: raw == "trainCommute" ? Self.timedNap.rawValue : raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown session kind \(raw)"))
        }
        self = kind
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .overnight: "Overnight"
        case .powerNap: "Power Nap"
        case .cycleNap: "Full Cycle Nap"
        case .timedNap: "Timed Nap"
        }
    }

    public var systemImage: String {
        switch self {
        case .overnight: "moon.stars.fill"
        case .powerNap: "bolt.horizontal.fill"
        case .cycleNap: "arrow.triangle.2.circlepath"
        case .timedNap: "timer"
        }
    }

    public var isNap: Bool { self != .overnight }

    public var minuteChoices: [Int] {
        switch self {
        case .powerNap: [15, 20, 25, 30]
        case .timedNap: [30, 45, 60, 90, 120]
        case .cycleNap, .overnight: []
        }
    }

    /// Keep a previously saved duration selectable when switching between kinds of nap.
    public func minuteChoices(including saved: Int) -> [Int] {
        let options = minuteChoices
        return options.isEmpty || options.contains(saved) ? options : (options + [saved]).sorted()
    }
}

public enum WakeRule {
    /// Movement this close before the target cycle end is taken as that cycle ending early.
    public static let earlyTolerance: TimeInterval = 15 * 60

    public static func decide(
        now: Date,
        plan: WakePlan,
        restless: Bool,
        allowEarly: Bool = true,
        kind: SleepSessionKind = .overnight
    ) -> WakeReason? {
        if let fixedStart = plan.fixedStart { return now >= fixedStart ? .fixedStart : nil }
        if now >= plan.windowEnd { return kind.isNap ? .napEnd : .deadline }
        guard now >= plan.windowStart else { return nil }
        if now >= plan.target {
            if plan.targetCycle != nil { return .cycleEnd }
            return kind.isNap ? .napEnd : .deadline
        }
        if allowEarly, restless, plan.targetCycle != nil, now >= plan.target.addingTimeInterval(-earlyTolerance) {
            return .movementAtCycleEnd
        }
        return nil
    }
}

public enum NapPlan {
    /// Builds a `WakePlan` for a power nap, full-cycle nap, or timed nap.
    public static func make(
        start: Date,
        kind: SleepSessionKind,
        profile: SleepProfile,
        durationMinutes: Int? = nil
    ) -> WakePlan {
        let napLatency = min(profile.latencyMinutes, 8)
        let onset = start.addingTimeInterval(napLatency * 60)
        switch kind {
        case .overnight:
            let end = start.addingTimeInterval(8 * 3600)
            return WakePlan(onset: start.addingTimeInterval(profile.latencyMinutes * 60),
                            cycleMinutes: profile.cycleMinutes,
                            windowStart: end.addingTimeInterval(-30 * 60),
                            windowEnd: end)
        case .powerNap:
            let mins = Double(min(max(durationMinutes ?? 25, 10), 40))
            let end = start.addingTimeInterval(mins * 60)
            let windowStart = max(start.addingTimeInterval(5 * 60), end.addingTimeInterval(-5 * 60))
            return WakePlan(onset: onset, cycleMinutes: profile.cycleMinutes, windowStart: windowStart, windowEnd: end)
        case .cycleNap:
            let mins = Double(durationMinutes ?? Int((profile.cycleMinutes + napLatency).rounded()))
            let end = start.addingTimeInterval(max(mins, 45) * 60)
            let windowStart = max(start.addingTimeInterval(15 * 60), end.addingTimeInterval(-20 * 60))
            return WakePlan(onset: onset, cycleMinutes: profile.cycleMinutes, windowStart: windowStart, windowEnd: end)
        case .timedNap:
            let mins = Double(min(max(durationMinutes ?? 45, 10), 240))
            let end = start.addingTimeInterval(mins * 60)
            let windowMinutes: Double = mins >= 75 ? 20 : 5
            let windowStart = max(start.addingTimeInterval(5 * 60), end.addingTimeInterval(-windowMinutes * 60))
            return WakePlan(onset: onset, cycleMinutes: profile.cycleMinutes, windowStart: windowStart, windowEnd: end)
        }
    }
}

// MARK: - Mornings

/// How the wake-up felt, tapped on the morning screen.
public enum WakeFeeling: String, Codable, CaseIterable, Sendable {
    case groggy, okay, fresh

    public var title: String {
        switch self {
        case .groggy: "Groggy"
        case .okay: "Okay"
        case .fresh: "Fresh"
        }
    }

    public var systemImage: String {
        switch self {
        case .groggy: "cloud.fog"
        case .okay: "cloud.sun"
        case .fresh: "sun.max"
        }
    }

    public var score: Double {
        switch self {
        case .groggy: 0
        case .okay: 1
        case .fresh: 2
        }
    }
}

/// The first event of the morning that I must be ready for.
public struct MorningEvent: Codable, Equatable, Sendable {
    public let title: String
    public let start: Date

    public init(title: String, start: Date) {
        self.title = title
        self.start = start
    }
}

public enum CalendarWake {
    /// Events that start sooner than this after bedtime are not a reason to cut the night short.
    public static let minimumNight: TimeInterval = 3 * 3600

    /// Critical wake does not ignore a short night or a ready time that has already passed.
    public static func earliestEvent(now: Date, critical: Bool) -> Date {
        critical ? now : now.addingTimeInterval(minimumNight)
    }

    /// The usual wake time can move earlier for an event. Travel is part of `readyMinutes`.
    public static func latestWake(usual: Date, event: MorningEvent?, readyMinutes: Int, now: Date, critical: Bool = false) -> Date {
        guard let event, event.start >= earliestEvent(now: now, critical: critical) else { return usual }
        let ready = event.start.addingTimeInterval(-Double(readyMinutes) * 60)
        if critical { return min(usual, max(now, ready)) }
        guard ready > now.addingTimeInterval(minimumNight) else { return usual }
        return min(usual, ready)
    }
}
