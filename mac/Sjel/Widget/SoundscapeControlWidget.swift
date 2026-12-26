import AppIntents
import SoundscapeKit
import SoundscapeUI
import SwiftUI
import WidgetKit

/// Stateful Control Center toggle showing live Soundscape playback & active mode.
struct SoundscapeMacToggleControl: ControlWidget {
    let kind = "io.github.larsboes.sjel.mac.control.toggle"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: kind, provider: SoundscapeControlValueProvider()) { value in
            ControlWidgetToggle(
                value.modeTitle,
                isOn: value.isPlaying,
                action: SetSoundscapePlayingIntent()
            ) { isOn in
                Label(
                    isOn ? value.modeTitle : "Soundscape",
                    systemImage: isOn ? "waveform" : value.modeSymbol
                )
            }
        }
        .displayName("Play / Pause Soundscape")
        .description("Toggle generative Soundscape playback with live status in Control Center.")
    }
}

/// Control Center widget to start a 25-minute Focus block.
struct SoundscapeMacFocusControl: ControlWidget {
    let kind = "io.github.larsboes.sjel.mac.control.focus25"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: kind) {
            ControlWidgetButton(action: StartFocusBlockIntent()) {
                Label("Focus 25m", systemImage: "timer")
            }
        }
        .displayName("Start 25m Focus")
        .description("Switch Soundscape to Focus mode and start a 25-minute timer.")
    }
}

/// Control Center widget to toggle the Flow 25/5 Pomodoro cycle.
struct SoundscapeMacFlowControl: ControlWidget {
    let kind = "io.github.larsboes.sjel.mac.control.flow"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: kind) {
            ControlWidgetButton(action: ToggleFlowCycleIntent()) {
                Label("Flow 25/5", systemImage: "repeat.circle")
            }
        }
        .displayName("Flow 25/5 Cycle")
        .description("Start or stop the 25-minute focus / 5-minute break cycle.")
    }
}
