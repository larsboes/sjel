import Foundation

/// When the night starts and when it must end, in minutes after midnight.
public struct SleepTimes: Equatable, Sendable {
    public var bed: Int
    public var wake: Int

    public init(bed: Int, wake: Int) {
        self.bed = bed
        self.wake = wake
    }

    static let day = 24 * 60

    /// Minutes in bed. A night can cross midnight.
    public var length: Int { ((wake - bed) % Self.day + Self.day) % Self.day }

    /// The full sleep cycles that fit after falling asleep.
    public func cycles(_ profile: SleepProfile) -> Int {
        max(0, Int((Double(length) - profile.latencyMinutes + 0.5) / profile.cycleMinutes))
    }

    /// The bedtime that leaves room for this many full cycles, rounded to an earlier five minutes.
    public static func bed(for cycles: Int, wake: Int, profile: SleepProfile) -> Int {
        let bed = Double(wake) - Double(cycles) * profile.cycleMinutes - profile.latencyMinutes
        return ((Int((bed / 5).rounded(.down)) * 5) % day + day) % day
    }
}
