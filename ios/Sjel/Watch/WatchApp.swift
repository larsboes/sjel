import SleepCore
import SwiftUI
import WatchKit

final class WatchDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        MainActor.assumeIsolated { WristAlarm.shared.start() }
    }

    /// The system relaunched the app for the scheduled smart-alarm session. Without a delegate set
    /// here, the system ends the session (Apple, "Using extended runtime sessions").
    func handle(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        MainActor.assumeIsolated { WristAlarm.shared.adopt(extendedRuntimeSession) }
    }
}

@main
struct SjelWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchDelegate

    var body: some Scene {
        WindowGroup { WristView(alarm: .shared) }
    }
}

private let nightAccent = Color(red: 0.62, green: 0.58, blue: 1.0)
private let dawnAccent = Color(red: 1.0, green: 0.66, blue: 0.38)

struct WristView: View {
    @Bindable var alarm: WristAlarm
    @Environment(\.scenePhase) private var scenePhase
    @State private var pulse = false
    @State private var breathing = false
    @State private var breathInhale = true
    @State private var breathTask: Task<Void, Never>?
    @State private var confirmationText: String?
    @State private var confirmationTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 8) {
            switch alarm.state {
            case .noNight:
                TabView {
                    soundPage
                    moodPage
                }
                .tabViewStyle(.verticalPage)
            case .scheduling:
                ProgressView()
                Text("Scheduling wrist alarm…").font(.footnote)
            case .armed(let start):
                icon("applewatch.radiowaves.left.and.right", nightAccent)
                Text("Wrist alarm armed").font(.headline)
                planLines
                TimelineView(.everyMinute) { context in
                    let remaining = max(0, start.timeIntervalSince(context.date))
                    let mins = Int((remaining / 60).rounded())
                    let h = mins / 60
                    let m = mins % 60
                    Text(h > 0 ? "Listening in \(h)h \(m)m" : "Listening in \(m)m")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(nightAccent.opacity(0.22), in: Capsule())
                        .foregroundStyle(nightAccent)
                }
                Text("Starts \(start.formatted(date: .omitted, time: .shortened))")
                    .font(.footnote).foregroundStyle(.secondary)
            case .listening:
                icon("waveform.path.ecg", nightAccent)
                    .scaleEffect(pulse ? 1.08 : 0.94)
                    .animation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true), value: pulse)
                    .onAppear { pulse = true }
                Text("Listening").font(.headline)
                planLines
                HStack(spacing: 10) {
                    if let bpm = alarm.latestHeartRate {
                        Label("\(Int(bpm))", systemImage: "heart.fill").foregroundStyle(.pink)
                    }
                    Label("\(alarm.activeMinutes)", systemImage: "figure.wave")
                }
                .font(.footnote.monospacedDigit())
            case .ringing(let reason):
                icon("sun.max.fill", dawnAccent)
                Text(reason.label).font(.footnote).multilineTextAlignment(.center)
                Button("I'm up") { alarm.stop() }
                    .buttonStyle(.glassProminent)
                    .tint(dawnAccent)
            case .done:
                icon("sun.horizon.fill", dawnAccent)
                Text("Good morning").font(.headline)
            case .failed(let message):
                icon("exclamationmark.triangle", .orange)
                Text(message).font(.footnote).multilineTextAlignment(.center)
                Button("Try again") { alarm.arm() }
                    .buttonStyle(.glass)
            }
        }
        .padding(.horizontal, 4)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                alarm.arm()
            } else {
                stopTransientTasks()
            }
        }
        .onDisappear { stopTransientTasks() }
    }

    private var soundPage: some View {
        ScrollView {
            VStack(spacing: 8) {
                icon("waveform", nightAccent)
                Text("Soundscape").font(.headline)

                if let statusLine = soundscapeStatusLine {
                    Text(statusLine)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(alarm.phoneSoundscapePlaying == true ? nightAccent : .secondary)
                }

                confirmation

                Button {
                    WKInterfaceDevice.current().play(.click)
                    alarm.sendSoundscapeCommand("toggle")
                    showConfirmation(alarm.phoneSoundscapePlaying == true ? "Paused" : "Toggled")
                } label: {
                    Label(
                        playPauseLabel,
                        systemImage: playPauseSymbol
                    )
                        .font(.caption2.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(nightAccent)

                WristButtonRow {
                    watchModeButton("Focus", raw: "focus")
                    watchModeButton("Study", raw: "study")
                    watchModeButton("Relax", raw: "relax")
                }

                Button {
                    toggleBreathPacer()
                } label: {
                    Label(
                        breathing ? (breathInhale ? "Inhale…" : "Exhale…") : "Breath Pacer",
                        systemImage: "lungs.fill"
                    )
                    .font(.caption2)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .tint(nightAccent)
            }
        }
    }

    private var moodPage: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("How are you?").font(.headline)
                confirmation
                GlassEffectContainer(spacing: 4) {
                    VStack(spacing: 4) {
                        WristButtonRow {
                            watchMoodButton("Great", raw: "awesome")
                            watchMoodButton("Good", raw: "good")
                            watchMoodButton("Okay", raw: "okay")
                        }
                        WristButtonRow {
                            watchMoodButton("Low", raw: "bad")
                            watchMoodButton("Rough", raw: "terrible")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var confirmation: some View {
        if let confirmationText {
            Text(confirmationText)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
                .transition(.opacity)
        }
    }

    private var soundscapeStatusLine: String? {
        guard let playing = alarm.phoneSoundscapePlaying else { return nil }
        let modeTitle = alarm.phoneSoundscapeModeTitle ?? alarm.phoneSoundscapeMode?.capitalized
        if let modeTitle {
            return "\(modeTitle) · \(playing ? "Playing" : "Paused")"
        }
        return playing ? "Playing on iPhone" : "Paused on iPhone"
    }

    private var playPauseLabel: String {
        guard let playing = alarm.phoneSoundscapePlaying else { return "Play / Pause" }
        return playing ? "Pause" : "Play"
    }

    private var playPauseSymbol: String {
        guard let playing = alarm.phoneSoundscapePlaying else { return "playpause.fill" }
        return playing ? "pause.fill" : "play.fill"
    }

    private func showConfirmation(_ text: String) {
        confirmationTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            confirmationText = text
        }
        confirmationTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                confirmationText = nil
            }
        }
    }

    private func watchModeButton(_ title: String, raw: String) -> some View {
        let isActive = alarm.phoneSoundscapeMode == raw
        return Button(title) {
            WKInterfaceDevice.current().play(.click)
            alarm.sendSoundscapeCommand("mode:\(raw)")
            showConfirmation("\(title) sent")
        }
        .font(.caption2.weight(isActive ? .semibold : .medium))
        .buttonStyle(.glass)
        .tint(isActive ? nightAccent : nil)
    }

    private func watchMoodButton(_ title: String, raw: String) -> some View {
        Button(title) {
            let sent = alarm.sendSoundscapeCommand("mood:\(raw)")
            WKInterfaceDevice.current().play(sent ? .click : .failure)
            showConfirmation(sent ? "\(title) sent or queued" : "Not sent. Try again.")
        }
        .font(.caption2.weight(.medium))
        .buttonStyle(.glass)
        .tint(dawnAccent)
    }

    private func stopTransientTasks() {
        breathTask?.cancel()
        breathTask = nil
        breathing = false
        confirmationTask?.cancel()
        confirmationTask = nil
    }

    private func toggleBreathPacer() {
        if breathing {
            breathTask?.cancel()
            breathTask = nil
            breathing = false
            return
        }
        breathing = true
        breathInhale = true
        WKInterfaceDevice.current().play(.start)
        breathTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5500))
                guard !Task.isCancelled else { break }
                breathInhale.toggle()
                WKInterfaceDevice.current().play(breathInhale ? .directionUp : .directionDown)
            }
        }
    }

    @ViewBuilder
    private var planLines: some View {
        if let plan = alarm.night?.plan {
            Text("Up by \(plan.windowEnd.formatted(date: .omitted, time: .shortened))")
                .font(.system(.title3, design: .rounded).weight(.light).monospacedDigit())
            if plan.targetCycle != nil {
                Text("Aiming \(plan.target.formatted(date: .omitted, time: .shortened))")
                    .font(.footnote).foregroundStyle(nightAccent)
            }
        }
    }

    private func icon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 30))
            .foregroundStyle(color)
            .frame(height: 38)
    }
}
