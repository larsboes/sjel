import Foundation

/// When the owner works and has time in the next weeks: the answer of `GET /api/calendar/hours`. `web/README.md#hours` owns the format and the rule.
/// The Hours page of the web app changes it.
public struct PlanHours: HomelabAnswer, Decodable, Equatable {
    public static let path = "api/calendar/hours", fileName = "hours.json"

    public enum Part: String, CaseIterable, Sendable { case free, work }
    public struct Day: Decodable, Equatable, Sendable {
        /// Such as `2027-01-04`.
        public let date: String
        /// Pairs of minutes after midnight, in order and without an overlap.
        public let work, free: [[Int]]
    }

    public let savedAt: Date
    public let days: [Day]
    enum CodingKeys: String, CodingKey { case savedAt = "saved_at", days }

    public static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self { try decode(Self.self, schema: 1, from: data) }

    /// The ranges of a day, in minutes after midnight. Nil for a day that the answer does not have, such as with an old copy.
    public func ranges(_ part: Part, on date: String) -> [Range<Int>]? {
        days.first { $0.date == date }.map { day in (part == .free ? day.free : day.work).compactMap { $0.count == 2 && $0[0] < $0[1] ? $0[0]..<$0[1] : nil } }
    }

    /// Whether the owner plans work at all. Without it, a choice between work and free time has no use.
    public var knowsWork: Bool { days.contains { !$0.work.isEmpty } }
}
