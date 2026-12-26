import Foundation

// What the iPhone and the Watch tell each other during a night, over WatchConnectivity.
// The iPhone owns the plan. The Watch listens near the wake anchor. Whichever side starts
// the wake tells the other.

public enum WristLink {
    /// Application-context key: the encoded `WristNight`, or absent when no night runs.
    public static let nightKey = "night"
    /// Message key: a `WakeReason` raw value. Sent by the side that starts the wake.
    public static let wakeKey = "wake"
    /// Message key: sent when the user stops the night/alarm on either device.
    public static let stopKey = "stopNight"
    /// Watch-to-iPhone application-context key: the latest arm status.
    public static let armStatusKey = "wristArmStatus"
    /// Watch-to-iPhone Soundscape remote command key ("toggle" or "mode:<rawValue>").
    public static let commandKey = "soundscapeCommand"
    /// iPhone-to-Watch Soundscape state keys.
    public static let soundscapePlayingKey = "soundscapePlaying"
    public static let soundscapeModeKey = "soundscapeMode"
    public static let soundscapeModeTitleKey = "soundscapeModeTitle"
    /// Watch-to-iPhone message key: heart rate readings, packed by `packHeart`.
    public static let heartKey = "heart"

    /// Time and bpm in turn, because a message takes property-list values only. The time of the reading
    /// goes along, so both devices judge the same data (`HeartTrend`), however late a message arrives.
    public static func packHeart(_ samples: [(date: Date, bpm: Double)]) -> [Double] {
        samples.flatMap { [$0.date.timeIntervalSinceReferenceDate, $0.bpm] }
    }

    public static func unpackHeart(_ value: Any?) -> [(date: Date, bpm: Double)] {
        guard let numbers = value as? [Double] else { return [] }
        return stride(from: 0, to: numbers.count - 1, by: 2).map {
            (Date(timeIntervalSinceReferenceDate: numbers[$0]), numbers[$0 + 1])
        }
    }
    /// The watchOS smart-alarm session runs at most this long (Apple, "Using extended runtime
    /// sessions", WatchKit documentation).
    public static let sessionLength: TimeInterval = 30 * 60
}

public struct WristNight: Codable, Equatable, Sendable {
    public let plan: WakePlan
    public let allowEarly: Bool
    /// Optional for plans sent by older iPhone builds.
    public let planID: UUID?
    /// Calibrated restlessness thresholds; optional for older iPhone/Watch builds.
    public let thresholds: WakeThresholds?

    public init(plan: WakePlan, allowEarly: Bool, planID: UUID? = UUID(), thresholds: WakeThresholds? = nil) {
        self.plan = plan
        self.allowEarly = allowEarly
        self.planID = planID
        self.thresholds = thresholds
    }

    public var effectiveThresholds: WakeThresholds {
        thresholds ?? .default
    }

    public var wakeAnchor: Date { plan.fixedStart ?? plan.windowEnd }

    /// End the smart-alarm session after the fixed start or latest smart wake, not before it.
    public func sessionStart(now: Date) -> Date {
        max(wakeAnchor.addingTimeInterval(-WristLink.sessionLength + 120), now.addingTimeInterval(60))
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }
    public static func decode(_ data: Data?) -> WristNight? {
        data.flatMap { try? JSONDecoder().decode(WristNight.self, from: $0) }
    }
}

public struct WristArmStatus: Codable, Equatable, Sendable {
    public let planID: UUID
    public let armed: Bool

    public init(planID: UUID, armed: Bool) {
        self.planID = planID
        self.armed = armed
    }

    public func confirms(_ night: WristNight?) -> Bool { armed && night?.planID == planID }

    public func encoded() -> Data? { try? JSONEncoder().encode(self) }
    public static func decode(_ data: Data?) -> WristArmStatus? {
        data.flatMap { try? JSONDecoder().decode(WristArmStatus.self, from: $0) }
    }
}

/// Heart rate climbs out of deep sleep towards REM and waking. Rising: the mean of the last three
/// minutes is at least `rise` bpm above the median of everything before. Defaults to `+6 bpm`
/// until calibrated from rated nights.
public enum HeartTrend {
    public static let rise = 6.0
    static let recent: TimeInterval = 3 * 60

    public static func riseDelta(_ samples: [(date: Date, bpm: Double)], now: Date) -> Double? {
        let cut = now.addingTimeInterval(-recent)
        let before = samples.filter { $0.date < cut }.map(\.bpm)
        let last = samples.filter { $0.date >= cut }.map(\.bpm)
        guard before.count >= 3, !last.isEmpty else { return nil }
        return (last.reduce(0, +) / Double(last.count)) - SleepProfile.median(before)
    }

    public static func rising(_ samples: [(date: Date, bpm: Double)], now: Date, rise: Double = Self.rise) -> Bool {
        guard let delta = riseDelta(samples, now: now) else { return false }
        return delta >= rise
    }
}
