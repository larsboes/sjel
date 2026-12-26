import ActivityKit
import AppIntents
import SoundscapeKit
import SwiftUI
import WidgetKit

struct SoundscapeLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SoundscapeActivityAttributes.self) { context in
            SoundscapeLiveActivityContent(state: context.state)
                .widgetURL(URL(string: context.state.isSleepNight ? "sjel://soundscape/sleep" : "sjel://soundscape"))
                .activityBackgroundTint(Color(red: 0.05, green: 0.06, blue: 0.10).opacity(0.84))
                .activitySystemActionForegroundColor(context.state.mode.accentColor)
        } dynamicIsland: { context in
            let state = context.state
            let accent = state.headphoneAlarmTargetDate != nil ? Color.orange : state.mode.accentColor
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        orbBadge(state: state, size: 32)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(state.modeTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(state.flowLabel ?? state.sleepWindowText ?? state.circadianPhase)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.72))
                                .lineLimit(1)
                        }
                    }
                }

                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 8) {
                        VStack(alignment: .trailing, spacing: 1) {
                            if let alarmDate = state.headphoneAlarmTargetDate, alarmDate > Date() {
                                Text(alarmDate, style: .timer)
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .contentTransition(.numericText())
                                    .foregroundStyle(.orange)
                                Text("Headphone Alarm")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.65))
                            } else if let endDate = state.sessionEndDate, endDate > Date() {
                                Text(endDate, style: .timer)
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .contentTransition(.numericText())
                                    .foregroundStyle(accent)
                                Text(endDate.formatted(date: .omitted, time: .shortened))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.65))
                            } else if let wakeDate = state.sleepWakeTargetDate {
                                Text(wakeDate.formatted(date: .omitted, time: .shortened))
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(accent)
                                if let cycle = state.sleepTargetCycle {
                                    Text("Cycle \(cycle)")
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.65))
                                }
                            }
                        }
                        Button(intent: ToggleSoundscapeIntent()) {
                            Image(systemName: state.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.title2)
                                .contentTransition(.symbolEffect(.replace))
                                .foregroundStyle(accent)
                        }
                        .buttonStyle(.plain)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        progressStrip(state: state, accent: accent)

                        HStack(spacing: 6) {
                            routePill(state: state, accent: accent)

                            if let recovery = state.recoveryText, !state.isSleepNight {
                                Text(recovery)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.72))
                                    .lineLimit(1)
                            } else if let bed = state.bedLevelPercent, state.isSleepNight {
                                Text("Bed \(bed)%")
                                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.72))
                            }

                            Spacer()

                            if !state.isSleepNight {
                                ForEach(state.quickModes, id: \.id) { quick in
                                    Button(intent: SetSoundscapeModeIntent(mode: quick)) {
                                        Text(quick.title)
                                            .font(.system(size: 11, weight: quick == state.mode ? .semibold : .medium))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(
                                                quick == state.mode ? quick.accentColor.opacity(0.32) : .white.opacity(0.10),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(.white)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: state.headphoneAlarmTargetDate != nil ? "headphones" : state.modeSymbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
            } compactTrailing: {
                if let alarmDate = state.headphoneAlarmTargetDate, alarmDate > Date() {
                    Text(alarmDate, style: .timer)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.orange)
                        .frame(maxWidth: 48)
                } else if let endDate = state.sessionEndDate, endDate > Date() {
                    Text(endDate, style: .timer)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(accent)
                        .frame(maxWidth: 48)
                } else if let wakeDate = state.sleepWakeTargetDate {
                    Text(wakeDate.formatted(date: .omitted, time: .shortened))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(accent)
                } else {
                    Image(systemName: state.isPlaying ? "waveform" : "pause.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(accent)
                }
            } minimal: {
                Image(systemName: state.headphoneAlarmTargetDate != nil ? "headphones" : state.modeSymbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
            }
            .widgetURL(URL(string: "sjel://soundscape"))
        }
        .supplementalActivityFamilies([.small])
    }

    func lockScreenBanner(state: SoundscapeActivityAttributes.ContentState) -> some View {
        let accent = state.headphoneAlarmTargetDate != nil ? Color.orange : state.mode.accentColor
        return ZStack {
            RadialGradient(
                colors: [accent.opacity(0.22), state.mode.secondaryColor.opacity(0.16), .clear],
                center: .topLeading,
                startRadius: 10,
                endRadius: 240
            )

            VStack(spacing: 10) {
                // Top row: Orb + Title/Subtitle + Right telemetry
                HStack(spacing: 12) {
                    orbBadge(state: state, size: 42)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(state.modeTitle)
                                .font(.headline)
                                .foregroundStyle(.white)
                            if let flow = state.flowLabel {
                                badge(flow, color: accent)
                            } else if let cycle = state.sleepTargetCycle, state.isSleepNight {
                                badge("Cycle \(cycle)", color: accent)
                            }
                        }

                        Text(subtitleText(state: state))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        if let alarmDate = state.headphoneAlarmTargetDate, alarmDate > Date() {
                            Label {
                                Text(alarmDate, style: .timer)
                                    .contentTransition(.numericText())
                            } icon: {
                                Image(systemName: "headphones")
                            }
                            .font(.headline.weight(.bold).monospacedDigit())
                            .foregroundStyle(.orange)
                            Text("by \(alarmDate.formatted(date: .omitted, time: .shortened))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.65))
                        } else if let endDate = state.sessionEndDate, endDate > Date() {
                            Text(endDate, style: .timer)
                                .font(.headline.weight(.bold).monospacedDigit())
                                .contentTransition(.numericText())
                                .foregroundStyle(accent)
                            Text("ends \(endDate.formatted(date: .omitted, time: .shortened))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.65))
                        } else if let wakeDate = state.sleepWakeTargetDate {
                            Text(wakeDate.formatted(date: .omitted, time: .shortened))
                                .font(.headline.weight(.bold).monospacedDigit())
                                .foregroundStyle(accent)
                            if let bed = state.bedLevelPercent {
                                Text("Wake · Bed \(bed)%")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.65))
                            } else {
                                Text("Target wake")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                        } else {
                            Text(state.isPlaying ? "Live" : "Paused")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(state.isPlaying ? accent : .white.opacity(0.65))
                            if let recovery = state.recoveryText {
                                Text(recovery)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                        }
                    }
                }

                // Middle row: Live progress bar (when timed or sleeping)
                progressStrip(state: state, accent: accent)

                // Bottom row: Route pill + Quick mode switchers + Play/Pause
                HStack(spacing: 6) {
                    routePill(state: state, accent: accent)

                    Spacer(minLength: 4)

                    if !state.isSleepNight {
                        ForEach(quickModes(for: state), id: \.id) { quick in
                            Button(intent: SetSoundscapeModeIntent(mode: quick)) {
                                Text(quick.title)
                                    .font(.system(size: 11, weight: quick == state.mode ? .semibold : .medium))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(
                                        quick == state.mode ? quick.accentColor.opacity(0.32) : .white.opacity(0.08),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button(intent: ToggleSoundscapeIntent()) {
                        Image(systemName: state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.caption.weight(.bold))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 30, height: 30)
                            .background(accent.opacity(0.32), in: Circle())
                            .overlay(Circle().strokeBorder(accent.opacity(0.65), lineWidth: 1))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private func progressStrip(state: SoundscapeActivityAttributes.ContentState, accent: Color) -> some View {
        if let start = state.sessionStartDate, let end = state.sessionEndDate, end > start {
            ProgressView(timerInterval: start...end, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .tint(accent)
        } else if state.isSleepNight, let bed = state.sleepBedtime, let wake = state.sleepWakeTargetDate, wake > bed {
            ProgressView(timerInterval: bed...wake, countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .tint(accent)
        }
    }

    private func orbBadge(state: SoundscapeActivityAttributes.ContentState, size: CGFloat) -> some View {
        let accent = state.headphoneAlarmTargetDate != nil ? Color.orange : state.mode.accentColor
        return ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [accent.opacity(0.60), state.mode.secondaryColor.opacity(0.38)],
                        center: .center,
                        startRadius: 2,
                        endRadius: size * 0.55
                    )
                )
                .frame(width: size, height: size)
                .overlay(Circle().strokeBorder(accent.opacity(0.55), lineWidth: 1))
            Image(systemName: state.headphoneAlarmTargetDate != nil ? "headphones" : state.modeSymbol)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    private func routePill(state: SoundscapeActivityAttributes.ContentState, accent: Color) -> some View {
        Label(
            state.isHeadphones ? state.outputName : "Speaker",
            systemImage: state.isHeadphones ? "headphones" : "speaker.wave.2"
        )
        .font(.system(size: 10, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.white.opacity(0.08), in: Capsule())
        .foregroundStyle(state.isHeadphones ? accent : .white.opacity(0.68))
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.24), in: Capsule())
            .foregroundStyle(color)
    }

    private func quickModes(for state: SoundscapeActivityAttributes.ContentState) -> [SoundscapeMode] {
        state.quickModes
    }

    private func subtitleText(state: SoundscapeActivityAttributes.ContentState) -> String {
        if state.isSleepNight {
            if let event = state.morningEventText {
                return "\(event) · \(state.circadianPhase)"
            }
            if let window = state.sleepWindowText {
                return "Window \(window) · \(state.circadianPhase)"
            }
        }
        return state.circadianPhase
    }
}

private struct SoundscapeLiveActivityContent: View {
    @Environment(\.activityFamily) private var activityFamily
    let state: SoundscapeActivityAttributes.ContentState

    var body: some View {
        let accent = state.headphoneAlarmTargetDate != nil ? Color.orange : state.mode.accentColor
        if activityFamily == .small {
            // Compact Apple Watch Smart Stack layout
            HStack(spacing: 8) {
                Image(systemName: state.headphoneAlarmTargetDate != nil ? "headphones" : state.modeSymbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.modeTitle)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let alarm = state.headphoneAlarmTargetDate, alarm > Date() {
                        Text(alarm, style: .timer)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.orange)
                    } else if let end = state.sessionEndDate, end > Date() {
                        Text(end, style: .timer)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(accent)
                    } else if let wake = state.sleepWakeTargetDate {
                        Text("Wake \(wake.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(accent)
                    } else {
                        Text(state.isPlaying ? state.circadianPhase : "Paused")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                Button(intent: ToggleSoundscapeIntent()) {
                    Image(systemName: state.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        } else {
            SoundscapeLiveActivity().lockScreenBanner(state: state)
        }
    }
}
