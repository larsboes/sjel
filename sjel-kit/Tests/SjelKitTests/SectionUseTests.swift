import Foundation
import SjelKit
import Testing

struct SectionUseTests {
    @Test func countsPerSectionAndDay() throws {
        let suite = "SectionUseTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let first = Date(timeIntervalSince1970: 0)

        SectionUse.record("rooms", now: first, calendar: calendar, in: defaults)
        SectionUse.record("rooms", now: first, calendar: calendar, in: defaults)
        SectionUse.record("rooms", now: first.addingTimeInterval(86_400), calendar: calendar, in: defaults)
        SectionUse.record("finance", now: first, calendar: calendar, in: defaults)

        #expect(SectionUse.counts(in: defaults) == [
            "rooms": ["1970-01-01": 2, "1970-01-02": 1],
            "finance": ["1970-01-01": 1],
        ])
    }
}
