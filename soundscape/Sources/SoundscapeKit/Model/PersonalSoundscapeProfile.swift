import Foundation

/// Time-of-day bucket for learning personal listening habits.
public enum DayBucket: String, Codable, CaseIterable, Sendable {
    case morning
    case midday
    case afternoon
    case evening
    case night

    public static func current(for date: Date = Date(), calendar: Calendar = .current) -> DayBucket {
        let hour = calendar.component(.hour, from: date)
        switch hour {
        case 5..<11: return .morning
        case 11..<14: return .midday
        case 14..<18: return .afternoon
        case 18..<22: return .evening
        default: return .night
        }
    }

    public var label: String {
        switch self {
        case .morning: "Morning"
        case .midday: "Midday"
        case .afternoon: "Afternoon"
        case .evening: "Evening"
        case .night: "Night"
        }
    }
}

/// Actionable personalized recommendation combining habit, circadian phase, and recovery.
public struct PersonalSuggestion: Equatable, Sendable {
    public let mode: SoundscapeMode
    public let params: SoundscapeParams
    public let title: String
    public let reason: String
    public let isLearnedHabit: Bool

    public init(
        mode: SoundscapeMode,
        params: SoundscapeParams,
        title: String,
        reason: String,
        isLearnedHabit: Bool
    ) {
        self.mode = mode
        self.params = params
        self.title = title
        self.reason = reason
        self.isLearnedHabit = isLearnedHabit
    }
}

/// On-device personalization profile that learns preferred modes by time of day and sculpt tastes.
public struct PersonalSoundscapeProfile: Codable, Equatable, Sendable {
    public var autoPersonalize: Bool
    public var bucketCounts: [String: [String: Int]]
    public var preferredParamsByMode: [String: SoundscapeParams]
    struct PreviousMix: Codable, Equatable, Sendable {
        let params: SoundscapeParams?
    }
    private var undoByMode: [String: PreviousMix]?
    public var totalSessions: Int
    public var updatedAt: Date

    public init(
        autoPersonalize: Bool = true,
        bucketCounts: [String: [String: Int]] = [:],
        preferredParamsByMode: [String: SoundscapeParams] = [:],
        totalSessions: Int = 0,
        updatedAt: Date = Date()
    ) {
        self.autoPersonalize = autoPersonalize
        self.bucketCounts = bucketCounts
        self.preferredParamsByMode = preferredParamsByMode
        self.totalSessions = totalSessions
        self.updatedAt = updatedAt
    }

    public mutating func recordModePlay(_ mode: SoundscapeMode, at date: Date = Date(), calendar: Calendar = .current) {
        guard mode != .adaptive && mode != .bedside else { return }
        let bucket = DayBucket.current(for: date, calendar: calendar).rawValue
        var counts = bucketCounts[bucket] ?? [:]
        counts[mode.rawValue, default: 0] += 1
        bucketCounts[bucket] = counts
        totalSessions += 1
        updatedAt = date
    }

    public mutating func recordParamPreference(_ params: SoundscapeParams, for mode: SoundscapeMode) {
        guard mode != .adaptive else { return }
        undoByMode?[mode.rawValue] = nil
        var blended = params
        if let existing = preferredParamsByMode[mode.rawValue] {
            let alpha = 0.45
            blended = SoundscapeParams(
                warmth: existing.warmth * (1 - alpha) + params.warmth * alpha,
                motion: existing.motion * (1 - alpha) + params.motion * alpha,
                density: existing.density * (1 - alpha) + params.density * alpha,
                space: existing.space * (1 - alpha) + params.space * alpha,
                pulse: existing.pulse * (1 - alpha) + params.pulse * alpha,
                brightness: existing.brightness * (1 - alpha) + params.brightness * alpha
            )
        }
        preferredParamsByMode[mode.rawValue] = blended
        updatedAt = Date()
    }

    package func canUndoComparison(for mode: SoundscapeMode) -> Bool { undoByMode?[mode.rawValue] != nil }

    mutating func choose(_ choice: SoundscapeParams, for mode: SoundscapeMode) {
        guard mode.supportsCoast else { return }
        let previous = preferredParamsByMode[mode.rawValue]
        guard choice != (previous ?? mode.defaultParams) else { return }
        if undoByMode == nil { undoByMode = [:] }
        undoByMode?[mode.rawValue] = PreviousMix(params: previous)
        preferredParamsByMode[mode.rawValue] = choice
        updatedAt = Date()
    }

    mutating func undoComparison(for mode: SoundscapeMode) {
        guard let old = undoByMode?.removeValue(forKey: mode.rawValue) else { return }
        preferredParamsByMode[mode.rawValue] = old.params
        updatedAt = Date()
    }

    public func tunedParams(for mode: SoundscapeMode, health: HealthSleepSummary?) -> SoundscapeParams {
        let base = preferredParamsByMode[mode.rawValue] ?? mode.defaultParams
        let scale = health?.adaptiveEnergyScale ?? 1.0
        return SoundscapeParams(
            warmth: base.warmth + (1.0 - scale) * 0.12,
            motion: base.motion * scale,
            density: base.density,
            space: base.space,
            pulse: base.pulse * scale,
            brightness: base.brightness * scale
        )
    }

    public func favoriteMode(for bucket: DayBucket) -> SoundscapeMode? {
        guard let counts = bucketCounts[bucket.rawValue] else { return nil }
        guard let top = counts.max(by: { $0.value < $1.value }), top.value >= 2,
              let mode = SoundscapeMode(rawValue: top.key) else {
            return nil
        }
        return mode
    }

    public func suggestion(at date: Date = Date(), calendar: Calendar = .current, health: HealthSleepSummary?) -> PersonalSuggestion {
        let bucket = DayBucket.current(for: date, calendar: calendar)
        let circadian = CircadianProfile.current(for: date, calendar: calendar, health: health)

        if let learned = favoriteMode(for: bucket) {
            let params = tunedParams(for: learned, health: health)
            let reason = health.map { "\($0.recoveryState.rawValue) recovery · Your usual \(bucket.label.lowercased()) pick" }
                ?? "Your usual \(bucket.label.lowercased()) pick"
            return PersonalSuggestion(
                mode: learned,
                params: params,
                title: learned.title,
                reason: reason,
                isLearnedHabit: true
            )
        }

        return PersonalSuggestion(
            mode: circadian.underlyingMode,
            params: circadian.params,
            title: circadian.underlyingMode.title,
            reason: circadian.insight,
            isLearnedHabit: false
        )
    }
}

public struct PersonalSoundscapeProfileStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = SoundscapeStorage.file("personal-profile.json")
        }
    }

    /// A new profile only when there is no file. See `SoundscapeStorage.read`.
    public func load() throws -> PersonalSoundscapeProfile {
        try SoundscapeStorage.read(PersonalSoundscapeProfile.self, from: fileURL) ?? PersonalSoundscapeProfile()
    }

    public func save(_ profile: PersonalSoundscapeProfile) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(profile)
        try data.write(to: fileURL, options: .atomic)
    }
}
