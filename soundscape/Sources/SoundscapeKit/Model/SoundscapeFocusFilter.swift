import AppIntents
import Foundation

extension SoundscapeMode: AppEnum {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Soundscape Mode"
    public static let caseDisplayRepresentations: [SoundscapeMode: DisplayRepresentation] = [
        .adaptive: "Adaptive",
        .focus: "Focus",
        .binaural: "Deep Flow",
        .study: "Study",
        .energize: "Energize",
        .transit: "Transit",
        .cafe: "Café",
        .brownNoise: "Brown Noise",
        .relax: "Relax",
        .meditate: "Meditate",
        .nightSky: "Night Sky",
        .rain: "Rain",
        .ocean: "Ocean",
        .forest: "Forest",
        .fireplace: "Fireplace",
        .sleep: "Sleep",
        .bedside: "Bedside"
    ]
}

/// Allows iOS/macOS Focus modes to automatically select a Soundscape mode.
public struct SoundscapeFocusFilter: SetFocusFilterIntent {
    public static let title: LocalizedStringResource = "Set Soundscape Mode"
    public static let description: IntentDescription? = IntentDescription(
        "Automatically switch Soundscape to a matching mode when this Focus is active."
    )

    @Parameter(title: "Mode", default: .focus)
    public var mode: SoundscapeMode

    @Dependency
    private var player: SoundscapePlayer

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "Soundscape · \(mode.title)")
    }

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        player.mode = mode
        return .result()
    }
}

/// Interactive AppIntent for WidgetKit & Shortcuts: toggles Soundscape play/pause.
/// `AudioPlaybackIntent` makes the system run `perform()` in the app's process, where
/// `SoundscapePlayer` is registered with `AppDependencyManager`.
public struct ToggleSoundscapeIntent: AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Toggle Soundscape"
    public static let description = IntentDescription("Play or pause the active Soundscape.")

    @Dependency
    private var player: SoundscapePlayer

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        player.togglePlayPause()
        return .result()
    }
}

/// Interactive AppIntent for WidgetKit & Shortcuts: switches Soundscape mode.
public struct SetSoundscapeModeIntent: AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Switch Soundscape Mode"
    public static let description = IntentDescription("Switch Soundscape to a chosen mode.")

    @Parameter(title: "Mode", default: .adaptive)
    public var mode: SoundscapeMode

    @Dependency
    private var player: SoundscapePlayer

    public init() {}

    public init(mode: SoundscapeMode) {
        self.mode = mode
    }

    @MainActor
    public func perform() async throws -> some IntentResult {
        player.mode = mode
        return .result()
    }
}

public struct StartFocusBlockIntent: AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Start 25m Focus"
    public static let description = IntentDescription("Switch to Focus mode and start a 25-minute session.")

    @Dependency
    private var player: SoundscapePlayer

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        player.mode = .focus
        player.startTimedSession(minutes: 25)
        return .result()
    }
}

/// Stateful Control Center toggle intent for `ControlWidgetToggle`.
public struct SetSoundscapePlayingIntent: SetValueIntent, AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Set Soundscape Playback"
    public static let description = IntentDescription("Play or pause Soundscape from Control Center.")

    @Parameter(title: "Playing")
    public var value: Bool

    @Dependency
    private var player: SoundscapePlayer

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        if value {
            if !player.isPlaying { player.play() }
        } else {
            if player.wakeChimeActive { player.stopWakeChime() }
            if player.isPlaying { player.pause() }
        }
        return .result()
    }
}

/// Interactive AppIntent for Control Center & Shortcuts: toggles the Flow 25/5 Pomodoro cycle.
public struct ToggleFlowCycleIntent: AudioPlaybackIntent {
    public static let title: LocalizedStringResource = "Toggle Flow 25/5"
    public static let description = IntentDescription("Start or stop the 25-minute focus / 5-minute break cycle.")

    @Dependency
    private var player: SoundscapePlayer

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        player.toggleFlowCycle()
        return .result()
    }
}
