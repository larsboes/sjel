import AppIntents
import SjelKit
import SoundscapeKit
import SoundscapeUI
import SwiftUI
import WidgetKit

struct SoundscapeToggleControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(
            kind: "io.github.larsboes.sjel.control.toggle",
            provider: SoundscapeControlValueProvider()
        ) { value in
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
        .displayName("Soundscape Play/Pause")
        .description("Toggle Soundscape playback with live status in Control Center, Lock Screen, or Action Button.")
    }
}

struct SoundscapeFocusBlockControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "io.github.larsboes.sjel.control.focus25") {
            ControlWidgetButton(action: StartFocusBlockIntent()) {
                Label("Focus 25m", systemImage: "timer")
            }
        }
        .displayName("Start 25m Focus")
        .description("Start a 25-minute Focus soundscape session.")
    }
}

struct SoundscapeFlowControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "io.github.larsboes.sjel.control.flow") {
            ControlWidgetButton(action: ToggleFlowCycleIntent()) {
                Label("Flow 25/5", systemImage: "repeat.circle")
            }
        }
        .displayName("Flow 25/5 Cycle")
        .description("Toggle a 25-minute focus / 5-minute break cycle.")
    }
}

struct OpenMoodCheckInControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Mood Check-In"
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "sjel://reflect/checkin")!))
    }
}

struct SjelMoodCheckInControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "io.github.larsboes.sjel.control.mood") {
            ControlWidgetButton(action: OpenMoodCheckInControlIntent()) {
                Label("Check In", systemImage: "sun.horizon.fill")
            }
        }
        .displayName("Mood Check-In")
        .description("Open Sjel directly to a quick mood check-in.")
    }
}

struct OpenCaptureControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Capture"
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(SjelRoute.capture.url))
    }
}

struct SjelCaptureControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "io.github.larsboes.sjel.control.capture") {
            ControlWidgetButton(action: OpenCaptureControlIntent()) {
                Label("Capture", systemImage: "plus.circle.fill")
            }
        }
        .displayName("Capture")
        .description("A new task, idea or note.")
    }
}
