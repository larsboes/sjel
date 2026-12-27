import Foundation

/// Counts how often each section is opened, per day, on this device only. It shows which features stay unused.
public enum SectionUse {
    public static let key = "sjel.sectionUse"

    /// Adds one opening of `section`. Call it when the owner switches to the section, not at launch.
    public static func record(_ section: String, now: Date = .now, calendar: Calendar = .current,
                              in defaults: UserDefaults = .standard) {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        var counts = counts(in: defaults)
        counts[section, default: [:]][day, default: 0] += 1
        defaults.set(counts, forKey: key)
    }

    /// Section to day (`yyyy-MM-dd`) to number of openings.
    public static func counts(in defaults: UserDefaults = .standard) -> [String: [String: Int]] {
        defaults.dictionary(forKey: key) as? [String: [String: Int]] ?? [:]
    }

    /// Ranks `sections` by total openings over the last `windowDays` days. Ties preserve the input order.
    public static func ranked(
        _ sections: [String],
        windowDays: Int = 14,
        now: Date = .now,
        calendar: Calendar = .current,
        in defaults: UserDefaults = .standard
    ) -> [String] {
        let all = counts(in: defaults)
        let allowedDays = Set((0..<max(windowDays, 1)).compactMap { offset -> String? in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: now) else { return nil }
            let parts = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        })
        let indexed = sections.enumerated().map { idx, section -> (Int, String, Int) in
            let total = (all[section] ?? [:]).reduce(0) { sum, entry in
                allowedDays.contains(entry.key) ? sum + entry.value : sum
            }
            return (idx, section, total)
        }
        return indexed.sorted { lhs, rhs in
            if lhs.2 != rhs.2 { return lhs.2 > rhs.2 }
            return lhs.0 < rhs.0
        }.map(\.1)
    }
}
