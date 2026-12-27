import Foundation
import Observation
import SwiftUI

/// Always-synced preferences that tune Sjel's adaptive rules and calm defaults across Mac and iPhone.
/// Synced through each app's `SjelSync` domain (`sjel.preferences`) and mirrored to the App Group for widgets.
public struct SjelPreferences: Codable, Sendable, Equatable {
    public static let syncKey = "sjel.preferences"
    public static let defaultsKey = "sjel.preferences.json"

    /// A departure leads Today within this many minutes.
    public var departureLeadMinutes: Int
    /// An event leads Today within this many minutes.
    public var eventLeadMinutes: Int
    /// Minutes from waking to leaving when no sleep plan overrides it.
    public var readyMinutes: Int
    /// Safety buffer added before a door-to-station ETA.
    public var stationBufferMinutes: Int
    /// Target hours of sleep per night.
    public var sleepNeedHours: Double
    /// Hours below `sleepNeedHours` that mark a night as short.
    public var shortNightMarginHours: Double
    /// Hours below `sleepNeedHours` that mark the weekly average as sleep debt.
    public var debtMarginHours: Double
    /// Hour (0-23) when the wind-down moment begins on a normal night.
    public var windDownHour: Int
    /// Hour (0-23) when evening planning (early start / week review) begins.
    public var eveningHour: Int
    /// Departures before this hour tomorrow trigger the early-start moment.
    public var earlyDepartureHour: Int
    /// Minutes kept free before the next event when sizing a focus block.
    public var focusBufferMinutes: Int
    /// Quiet moment kinds muted by the owner. Never hides leads, decisions, homelab alerts, trips, or missing access.
    public var mutedQuietAreas: Set<String>
    /// Card fill opacity for the translucent Mac window (0.35...1.0).
    public var macCardOpacity: Double
    /// How the living backdrop adapts (`clock`, `solar`, or `off`).
    public var backdropMode: SjelBackdropMode
    /// Preferred spacing density for card layouts.
    public var density: SjelDensity
    /// High-contrast accent preset (teal by default).
    public var accentPreset: SjelAccentPreset

    public init(
        departureLeadMinutes: Int = MomentComposer.departureLeadMinutes,
        eventLeadMinutes: Int = MomentComposer.eventLeadMinutes,
        readyMinutes: Int = 60,
        stationBufferMinutes: Int = 10,
        sleepNeedHours: Double = MomentComposer.sleepNeedHours,
        shortNightMarginHours: Double = MomentComposer.shortNightMarginHours,
        debtMarginHours: Double = MomentComposer.debtMarginHours,
        windDownHour: Int = MomentComposer.windDownHour,
        eveningHour: Int = MomentComposer.eveningHour,
        earlyDepartureHour: Int = MomentComposer.earlyDepartureHour,
        focusBufferMinutes: Int = MomentComposer.focusBufferMinutes,
        mutedQuietAreas: Set<String> = [],
        macCardOpacity: Double = 0.72,
        backdropMode: SjelBackdropMode = .clock,
        density: SjelDensity = .comfortable,
        accentPreset: SjelAccentPreset = .teal
    ) {
        self.departureLeadMinutes = departureLeadMinutes
        self.eventLeadMinutes = eventLeadMinutes
        self.readyMinutes = readyMinutes
        self.stationBufferMinutes = stationBufferMinutes
        self.sleepNeedHours = sleepNeedHours
        self.shortNightMarginHours = shortNightMarginHours
        self.debtMarginHours = debtMarginHours
        self.windDownHour = windDownHour
        self.eveningHour = eveningHour
        self.earlyDepartureHour = earlyDepartureHour
        self.focusBufferMinutes = focusBufferMinutes
        self.mutedQuietAreas = mutedQuietAreas
        self.macCardOpacity = macCardOpacity
        self.backdropMode = backdropMode
        self.density = density
        self.accentPreset = accentPreset
        clamp()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SjelPreferences()
        self.departureLeadMinutes = try c.decodeIfPresent(Int.self, forKey: .departureLeadMinutes) ?? d.departureLeadMinutes
        self.eventLeadMinutes = try c.decodeIfPresent(Int.self, forKey: .eventLeadMinutes) ?? d.eventLeadMinutes
        self.readyMinutes = try c.decodeIfPresent(Int.self, forKey: .readyMinutes) ?? d.readyMinutes
        self.stationBufferMinutes = try c.decodeIfPresent(Int.self, forKey: .stationBufferMinutes) ?? d.stationBufferMinutes
        self.sleepNeedHours = try c.decodeIfPresent(Double.self, forKey: .sleepNeedHours) ?? d.sleepNeedHours
        self.shortNightMarginHours = try c.decodeIfPresent(Double.self, forKey: .shortNightMarginHours) ?? d.shortNightMarginHours
        self.debtMarginHours = try c.decodeIfPresent(Double.self, forKey: .debtMarginHours) ?? d.debtMarginHours
        self.windDownHour = try c.decodeIfPresent(Int.self, forKey: .windDownHour) ?? d.windDownHour
        self.eveningHour = try c.decodeIfPresent(Int.self, forKey: .eveningHour) ?? d.eveningHour
        self.earlyDepartureHour = try c.decodeIfPresent(Int.self, forKey: .earlyDepartureHour) ?? d.earlyDepartureHour
        self.focusBufferMinutes = try c.decodeIfPresent(Int.self, forKey: .focusBufferMinutes) ?? d.focusBufferMinutes
        self.mutedQuietAreas = try c.decodeIfPresent(Set<String>.self, forKey: .mutedQuietAreas) ?? d.mutedQuietAreas
        self.macCardOpacity = try c.decodeIfPresent(Double.self, forKey: .macCardOpacity) ?? d.macCardOpacity
        self.backdropMode = try c.decodeIfPresent(SjelBackdropMode.self, forKey: .backdropMode) ?? d.backdropMode
        self.density = try c.decodeIfPresent(SjelDensity.self, forKey: .density) ?? d.density
        self.accentPreset = try c.decodeIfPresent(SjelAccentPreset.self, forKey: .accentPreset) ?? d.accentPreset
        clamp()
    }

    /// Ensures every field stays inside a sane operating range.
    public mutating func clamp() {
        departureLeadMinutes = min(max(departureLeadMinutes, 10), 240)
        eventLeadMinutes = min(max(eventLeadMinutes, 10), 240)
        readyMinutes = min(max(readyMinutes, 10), 240)
        stationBufferMinutes = min(max(stationBufferMinutes, 0), 90)
        sleepNeedHours = min(max(sleepNeedHours, 5.0), 11.0)
        shortNightMarginHours = min(max(shortNightMarginHours, 0.25), 4.0)
        debtMarginHours = min(max(debtMarginHours, 0.25), 3.0)
        windDownHour = min(max(windDownHour, 17), 23)
        eveningHour = min(max(eveningHour, 15), 22)
        earlyDepartureHour = min(max(earlyDepartureHour, 4), 12)
        focusBufferMinutes = min(max(focusBufferMinutes, 0), 60)
        macCardOpacity = min(max(macCardOpacity, 0.35), 1.0)
    }

    /// Returns a clamped copy.
    public func clamped() -> SjelPreferences {
        var copy = self
        copy.clamp()
        return copy
    }

    /// Sorted-key JSON so `SjelSync` skips no-op rewrites.
    public func encodeCanonical() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(clamped()) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func decodeCanonical(_ json: String) -> SjelPreferences? {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(SjelPreferences.self, from: data)
        else { return nil }
        return decoded.clamped()
    }

    /// Loads from a `UserDefaults` store (App Group mirror for widgets, or a temp suite in tests).
    public static func load(from defaults: UserDefaults) -> SjelPreferences {
        guard let json = defaults.string(forKey: defaultsKey),
              let prefs = decodeCanonical(json)
        else { return SjelPreferences() }
        return prefs
    }

    /// Saves canonical JSON into a `UserDefaults` store.
    public func save(to defaults: UserDefaults) {
        if let json = encodeCanonical() {
            defaults.set(json, forKey: Self.defaultsKey)
        }
    }

    /// Mirrors into the shared App Group so widgets read the exact same thresholds.
    public static func appGroupDefaults() -> UserDefaults? {
        UserDefaults(suiteName: "group.io.github.larsboes.sjel")
    }
}

/// Observable wrapper around `SjelPreferences` shared by the app, Settings, and `SjelSync`.
/// Every change saves immediately to the configured `UserDefaults` (App Group by default) so widgets stay in sync.
@MainActor
@Observable
public final class SjelPreferencesStore {
    public var value: SjelPreferences {
        didSet {
            let clamped = value.clamped()
            if clamped != value {
                value = clamped
                return
            }
            if value != oldValue {
                save()
            }
        }
    }

    private let defaults: UserDefaults?

    public init(defaults: UserDefaults? = SjelPreferences.appGroupDefaults()) {
        self.defaults = defaults
        self.value = defaults.map(SjelPreferences.load(from:)) ?? SjelPreferences()
    }

    /// Canonical JSON for `SjelSync.read`.
    public func readCanonical() -> String? {
        value.encodeCanonical()
    }

    /// Applies a remote copy from `SjelSync.apply`. Returns false if the JSON cannot be decoded.
    public func applyCanonical(_ json: String) -> Bool {
        guard let decoded = SjelPreferences.decodeCanonical(json) else { return false }
        if decoded != value {
            value = decoded
        } else {
            save()
        }
        return true
    }

    private func save() {
        if let defaults { value.save(to: defaults) }
    }
}

/// Shared grouped Settings sections for Today's adaptive thresholds and quiet rules.
/// Used on both iPhone (`SjelForm`) and Mac (`Form(.grouped)`).
public struct SjelPreferencesSections: View {
    @Bindable var store: SjelPreferencesStore

    public init(store: SjelPreferencesStore) {
        self.store = store
    }

    public var body: some View {
        Section {
            Stepper("Departure lead: \(store.value.departureLeadMinutes) min",
                    value: $store.value.departureLeadMinutes, in: 15...240, step: 15)
            Stepper("Event lead: \(store.value.eventLeadMinutes) min",
                    value: $store.value.eventLeadMinutes, in: 15...240, step: 15)
            Stepper("Station buffer: \(store.value.stationBufferMinutes) min",
                    value: $store.value.stationBufferMinutes, in: 0...60, step: 5)
        } header: {
            Text("Travel & Timing")
        } footer: {
            Text("Synced across iPhone and Mac through SjelSync.")
        }

        Section("Sleep & Focus") {
            Stepper(String(format: "Sleep need: %.1f h", store.value.sleepNeedHours),
                    value: $store.value.sleepNeedHours, in: 5.5...10.5, step: 0.5)
            Stepper("Wind down: \(String(format: "%02d:00", store.value.windDownHour))",
                    value: $store.value.windDownHour, in: 18...23)
            Stepper("Early start before: \(String(format: "%02d:00", store.value.earlyDepartureHour))",
                    value: $store.value.earlyDepartureHour, in: 5...11)
            Stepper("Focus buffer: \(store.value.focusBufferMinutes) min",
                    value: $store.value.focusBufferMinutes, in: 0...30, step: 5)
        }

        Section {
            Picker("Backdrop", selection: $store.value.backdropMode) {
                ForEach(SjelBackdropMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Picker("Density", selection: $store.value.density) {
                ForEach(SjelDensity.allCases) { density in
                    Text(density.title).tag(density)
                }
            }
            Picker("Accent", selection: $store.value.accentPreset) {
                ForEach(SjelAccentPreset.allCases) { preset in
                    Text(preset.title).tag(preset)
                }
            }
        } header: {
            Text("Look & Adaptivity")
        }

        Section {
            Toggle("Mute quiet \"Playing\" line", isOn: quietBinding("playing"))
        } header: {
            Text("Quiet Rules")
        } footer: {
            Text("Urgent alerts, decisions, homelab issues, active trips, and missing access are never muted.")
        }
    }

    private func quietBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { store.value.mutedQuietAreas.contains(key) },
            set: { muted in
                if muted { store.value.mutedQuietAreas.insert(key) }
                else { store.value.mutedQuietAreas.remove(key) }
            }
        )
    }
}
