import Foundation
import Observation
import SwiftUI

/// Which kind of screen an app uses where it has both a web page and a native screen for the same job.
public enum ScreenMix: String, CaseIterable, Sendable {
    /// Each screen as the app was built: a web page where it does more.
    case both
    /// The native screens. A web page without one leaves the lists and opens only from the search or a link.
    case nativeOnly = "native"

    public var title: String {
        switch self {
        case .both: "Best of Both"
        case .nativeOnly: "Native Only"
        }
    }

    /// - Parameter search: what this device calls its search.
    func detail(search: String) -> String {
        switch self {
        case .both: "Web pages where they do more. Native where the device does it better."
        case .nativeOnly: "Native screens only. They also open without a connection. Graph, People and other web pages stay in \(search)."
        }
    }
}

/// Which screens the lists of an app show on this device. A hidden screen still opens from the search, a link and More Screens.
@MainActor @Observable public final class ScreenChoice {
    public static let shared = ScreenChoice()

    private static let key = "sjel.screens", nativeKey = "sjel.screens.native", mixKey = "sjel.screens.mix"
    private let defaults: UserDefaults
    /// Only what the owner changed, so a new default still applies to the rest.
    private var changes: [String: Bool]
    /// What the owner changed in Native Only. It stays apart, so `changes` are as before after the switch back.
    private var nativeChanges: [String: Bool]

    public var mix: ScreenMix {
        didSet {
            // The default is not saved. A value of a newer version reads as the default.
            if mix == .both { defaults.removeObject(forKey: Self.mixKey) } else { defaults.set(mix.rawValue, forKey: Self.mixKey) }
        }
    }
    public var isNativeOnly: Bool { mix == .nativeOnly }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        changes = defaults.dictionary(forKey: Self.key) as? [String: Bool] ?? [:]
        nativeChanges = defaults.dictionary(forKey: Self.nativeKey) as? [String: Bool] ?? [:]
        mix = defaults.string(forKey: Self.mixKey).flatMap(ScreenMix.init) ?? .both
    }

    /// - Parameter standsIn: a web page of Best of Both is shown there, and this native screen takes its place in Native Only.
    public func isShown(_ id: String, byDefault: Bool, standsIn: Bool = false) -> Bool {
        isNativeOnly ? nativeChanges[id] ?? (isShownInBoth(id, byDefault: byDefault) || standsIn) : isShownInBoth(id, byDefault: byDefault)
    }

    /// The choice in Best of Both, also while Native Only is on.
    public func isShownInBoth(_ id: String, byDefault: Bool) -> Bool { changes[id] ?? byDefault }

    public func show(_ isShown: Bool, _ id: String, byDefault: Bool, standsIn: Bool = false) {
        if isNativeOnly {
            nativeChanges[id] = isShown == (isShownInBoth(id, byDefault: byDefault) || standsIn) ? nil : isShown
            defaults.set(nativeChanges, forKey: Self.nativeKey)
        } else {
            changes[id] = isShown == byDefault ? nil : isShown
            defaults.set(changes, forKey: Self.key)
        }
    }
}

/// The two ways as rows, for the settings of both apps.
public struct ScreenMixRows: View {
    @Bindable var choice: ScreenChoice
    let search: String

    /// - Parameter search: what this device calls its search.
    public init(_ choice: ScreenChoice, search: String) { (self.choice, self.search) = (choice, search) }

    public var body: some View {
        ForEach(ScreenMix.allCases, id: \.self) { mix in
            let isChosen = choice.mix == mix
            Button { withAnimation(.smooth) { choice.mix = mix } } label: {
                HStack(spacing: SjelSpacing.m) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mix.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                        Text(mix.detail(search: search)).font(.subheadline).foregroundStyle(SjelText.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor).opacity(isChosen ? 1 : 0).accessibilityHidden(true)
                }
                .multilineTextAlignment(.leading)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
            .accessibilityIdentifier("sjel.screens.mix.\(mix.rawValue)")
        }
    }
}
