import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Shared snapshot read by WidgetKit timelines and written by SoundscapePlayer (0% background CPU).
public struct SoundscapeSharedSnapshot: Codable, Equatable, Sendable {
    public var mode: SoundscapeMode
    public var isPlaying: Bool
    public var circadianPhase: String
    public var healthSummary: HealthSleepSummary?
    public var sessionEndDate: Date?
    public var headphoneAlarmTargetDate: Date?
    public var pinnedModes: [SoundscapeMode]
    public var updatedAt: Date
    /// The name of the own sound that plays in place of `mode`.
    public var ownTitle: String?

    /// The name to show for what plays.
    public var title: String { ownTitle ?? mode.title }

    public init(
        mode: SoundscapeMode = .adaptive,
        isPlaying: Bool = false,
        circadianPhase: String = CircadianProfile.current().phaseName,
        healthSummary: HealthSleepSummary? = nil,
        sessionEndDate: Date? = nil,
        headphoneAlarmTargetDate: Date? = nil,
        pinnedModes: [SoundscapeMode] = [.adaptive, .focus, .study, .ocean, .fireplace, .sleep],
        updatedAt: Date = Date(),
        ownTitle: String? = nil
    ) {
        self.mode = mode
        self.isPlaying = isPlaying
        self.circadianPhase = circadianPhase
        self.healthSummary = healthSummary
        self.sessionEndDate = sessionEndDate
        self.headphoneAlarmTargetDate = headphoneAlarmTargetDate
        self.pinnedModes = pinnedModes
        self.updatedAt = updatedAt
        self.ownTitle = ownTitle
    }

    private enum CodingKeys: String, CodingKey {
        case mode, isPlaying, circadianPhase, healthSummary, sessionEndDate, headphoneAlarmTargetDate, pinnedModes, updatedAt, ownTitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            mode: try c.decodeIfPresent(SoundscapeMode.self, forKey: .mode) ?? .adaptive,
            isPlaying: try c.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false,
            circadianPhase: try c.decodeIfPresent(String.self, forKey: .circadianPhase) ?? CircadianProfile.current().phaseName,
            healthSummary: try c.decodeIfPresent(HealthSleepSummary.self, forKey: .healthSummary),
            sessionEndDate: try c.decodeIfPresent(Date.self, forKey: .sessionEndDate),
            headphoneAlarmTargetDate: try c.decodeIfPresent(Date.self, forKey: .headphoneAlarmTargetDate),
            pinnedModes: try c.decodeIfPresent([SoundscapeMode].self, forKey: .pinnedModes) ?? [.adaptive, .focus, .study, .ocean, .fireplace, .sleep],
            updatedAt: try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date(),
            ownTitle: try c.decodeIfPresent(String.self, forKey: .ownTitle)
        )
    }
}

public struct SoundscapeSharedStore: Sendable {
    /// macOS accepts a team-ID prefix, which needs no registration in the developer account.
    /// iOS needs the `group.` form, registered by automatic signing (`deploy.sh` passes
    /// `-allowProvisioningUpdates`). Source: developer.apple.com/documentation/bundleresources/
    /// entitlements/com.apple.security.application-groups. Keep in sync with both project.yml files.
    #if os(macOS)
    public static let appGroupID = "52Q4FQ5XN8.io.github.larsboes.sjel"
    #else
    public static let appGroupID = "group.io.github.larsboes.sjel"
    #endif
    public static let widgetKind = "io.github.larsboes.sjel.soundscape.widget"
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if fileURL == nil { SoundscapeStorage.checkNotTesting("SoundscapeSharedStore in the App Group container") }
        if let fileURL {
            self.fileURL = fileURL
        } else if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID) {
            self.fileURL = groupURL.appendingPathComponent("soundscape-state.json")
        } else {
            self.fileURL = SoundscapeStorage.file("shared-state.json")
        }
    }

    public func load() -> SoundscapeSharedSnapshot {
        guard let data = try? Data(contentsOf: fileURL) else {
            return SoundscapeSharedSnapshot()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(SoundscapeSharedSnapshot.self, from: data)) ?? SoundscapeSharedSnapshot()
    }

    public func save(_ snapshot: SoundscapeSharedSnapshot) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL, options: .atomic)
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: Self.widgetKind)
        ControlCenter.shared.reloadAllControls()
        #endif
    }
}
