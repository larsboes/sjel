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
}
