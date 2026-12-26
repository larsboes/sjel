import Foundation

/// Sleep facts for the adaptive Today moments (`MomentContext.Rest` in SjelKit). Apple Health
/// wins where it has a value; Sjel's overnight log fills the gaps. Naps do not count.
public struct RestSummary: Equatable, Sendable {
    public var lastNightHours: Double?
    public var weekAverageHours: Double?
    public var previousWeekAverageHours: Double?
    public var freshWakes: Int
    public var groggyWakes: Int

    /// Health or a logged night older than this is not "last night".
    public static let lastNightWindow: TimeInterval = 36 * 3600

    /// Nil when neither source knows anything.
    public static func make(history: [NightRecord], health: HealthSleepSummary?, now: Date = Date()) -> RestSummary? {
        let week: TimeInterval = 7 * 86_400
        let overnight = history.filter { $0.sessionKind == .overnight && $0.stoppedAt <= now }
        func logged(from start: TimeInterval, to end: TimeInterval) -> [NightRecord] {
            overnight.filter { now.timeIntervalSince($0.stoppedAt) >= start && now.timeIntervalSince($0.stoppedAt) < end }
        }
        func mean(_ records: [NightRecord]) -> Double? {
            records.isEmpty ? nil : records.map(\.sleptHours).reduce(0, +) / Double(records.count)
        }
        let thisWeek = logged(from: 0, to: week)
        let freshHealth = health.flatMap { now.timeIntervalSince($0.updatedAt) < lastNightWindow ? $0 : nil }
        let summary = RestSummary(
            lastNightHours: freshHealth?.lastSleepHours ?? logged(from: 0, to: lastNightWindow).first?.sleptHours,
            weekAverageHours: freshHealth?.averageSleepHours7d ?? mean(thisWeek),
            previousWeekAverageHours: mean(logged(from: week, to: 2 * week)),
            freshWakes: thisWeek.count { $0.feeling == .fresh },
            groggyWakes: thisWeek.count { $0.feeling == .groggy }
        )
        let empty = RestSummary(lastNightHours: nil, weekAverageHours: nil, previousWeekAverageHours: nil,
                                freshWakes: 0, groggyWakes: 0)
        return summary == empty ? nil : summary
    }
}
