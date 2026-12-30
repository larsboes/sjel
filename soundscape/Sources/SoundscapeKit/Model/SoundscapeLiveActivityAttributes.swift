#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Foundation

/// Live Activity payload shared between the iPhone app and SjelWidget.
public struct SoundscapeActivityAttributes: ActivityAttributes, Sendable {
    public struct ContentState: Codable, Hashable, Sendable {
        public var modeRawValue: String
        public var modeTitle: String
        public var modeSymbol: String
        public var circadianPhase: String
        public var isPlaying: Bool
        public var sessionStartDate: Date?
        public var sessionEndDate: Date?
        public var flowLabel: String?
        public var headphoneAlarmTargetDate: Date?
        public var sleepBedtime: Date?
        public var sleepWakeTargetDate: Date?
        public var sleepWindowText: String?
        public var sleepTargetCycle: Int?
        public var bedLevelPercent: Int?
        public var recoveryText: String?
        public var morningEventText: String?
        public var isSleepNight: Bool
        public var isHeadphones: Bool
        public var outputName: String
        public var pinnedModeRawValues: [String]

        public var mode: SoundscapeMode {
            SoundscapeMode(rawValue: modeRawValue) ?? .adaptive
        }

        public var quickModes: [SoundscapeMode] {
            let pinned = pinnedModeRawValues.compactMap(SoundscapeMode.init(rawValue:))
                .filter { $0 != .bedside && $0 != .adaptive }
            var list = pinned.isEmpty ? [SoundscapeMode.focus, .study, .relax] : pinned
            if !list.contains(mode), mode != .bedside, mode != .adaptive {
                list.insert(mode, at: 0)
            }
            return Array(list.prefix(3))
        }

        public init(
            mode: SoundscapeMode,
            circadianPhase: String,
            isPlaying: Bool,
            sessionStartDate: Date? = nil,
            sessionEndDate: Date? = nil,
            flowLabel: String? = nil,
            headphoneAlarmTargetDate: Date? = nil,
            sleepBedtime: Date? = nil,
            sleepWakeTargetDate: Date? = nil,
            sleepWindowText: String? = nil,
            sleepTargetCycle: Int? = nil,
            bedLevelPercent: Int? = nil,
            recoveryText: String? = nil,
            morningEventText: String? = nil,
            isSleepNight: Bool = false,
            isHeadphones: Bool = false,
            outputName: String = "iPhone Speaker",
            pinnedModes: [SoundscapeMode] = [.focus, .study, .relax],
            title: String? = nil
        ) {
            self.modeRawValue = mode.rawValue
            self.modeTitle = isSleepNight ? "Sleep Night" : title ?? mode.title
            self.modeSymbol = isSleepNight ? "moon.stars.fill" : mode.systemImage
            self.circadianPhase = circadianPhase
            self.isPlaying = isPlaying
            self.sessionStartDate = sessionStartDate
            self.sessionEndDate = sessionEndDate
            self.flowLabel = flowLabel
            self.headphoneAlarmTargetDate = headphoneAlarmTargetDate
            self.sleepBedtime = sleepBedtime
            self.sleepWakeTargetDate = sleepWakeTargetDate
            self.sleepWindowText = sleepWindowText
            self.sleepTargetCycle = sleepTargetCycle
            self.bedLevelPercent = bedLevelPercent
            self.recoveryText = recoveryText
            self.morningEventText = morningEventText
            self.isSleepNight = isSleepNight
            self.isHeadphones = isHeadphones
            self.outputName = outputName
            self.pinnedModeRawValues = pinnedModes.map(\.rawValue)
        }
    }

    public init() {}
}
#endif
