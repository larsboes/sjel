import Foundation
import Observation

/// Which screens the lists of an app show on this device. A hidden screen still opens from the search, a link and More Screens.
@MainActor @Observable public final class ScreenChoice {
    public static let shared = ScreenChoice()

    private static let key = "sjel.screens"
    private let defaults: UserDefaults
    /// Only what the owner changed, so a new default still applies to the rest.
    private var changes: [String: Bool]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        changes = defaults.dictionary(forKey: Self.key) as? [String: Bool] ?? [:]
    }

    public func isShown(_ id: String, byDefault: Bool) -> Bool { changes[id] ?? byDefault }

    public func show(_ isShown: Bool, _ id: String, byDefault: Bool) {
        changes[id] = isShown == byDefault ? nil : isShown
        defaults.set(changes, forKey: Self.key)
    }
}
