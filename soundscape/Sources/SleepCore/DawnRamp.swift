import Foundation

/// Brightness of the bedroom dawn light: it rises from 1 % to full over `seconds` before the
/// wake target, and is full once the wake starts. Dawn light before waking reduced reported
/// sleep inertia in small studies (Giménez et al. 2010, van de Werken et al. 2010).
public enum DawnRamp {
    public static let seconds: TimeInterval = 30 * 60

    /// Brightness in percent (1...100), or nil before the ramp starts. Pass the current plan's
    /// target on every call, so the ramp follows the plan when it moves.
    public static func brightness(now: Date, target: Date, waking: Bool) -> Int? {
        if waking { return 100 }
        let start = target.addingTimeInterval(-seconds)
        guard now >= start else { return nil }
        let fraction = min(1, now.timeIntervalSince(start) / seconds)
        return max(1, Int((fraction * 100).rounded()))
    }
}
