import SoundscapeKit
import SwiftUI

struct SoundscapeTunePanel: View {
    @Bindable var player: SoundscapePlayer
    @State private var newPresetName = ""
    @State private var fineTuneExpanded = false
    @State private var showingSaveMix = false

    var body: some View {
        if player.mode.supportsHold && !player.wakeChimeActive {
            SettingsGroup("Harmony") {
                Button(player.heldChord == nil ? "Hold chord" : "Release harmony",
                       systemImage: player.heldChord == nil ? "pin" : "pin.slash",
                       action: player.toggleHold)
                    .disabled(!player.isPlaying && player.heldChord == nil)
                    .accessibilityIdentifier("soundscape.tune.hold")
                    .help("Hold the current chord while the sound and timer continue. Save the mix to return to it.")
            }
        }

        if player.mode.supportsCoast {
            SettingsGroup("Arrangement") { CoastalControls(player: player) }
        }

        SettingsGroup("Tone") {
            Menu("Apply a tone") {
                tone("Deep Work", .init(warmth: 0.62, motion: 0.40, density: 0.60, space: 0.52, pulse: 0.42, brightness: 0.44))
                tone("Warm & Cozy", .init(warmth: 0.90, motion: 0.38, density: 0.45, space: 0.74, pulse: 0.08, brightness: 0.24))
                tone("Night Air", .init(warmth: 0.86, motion: 0.24, density: 0.34, space: 0.84, pulse: 0.0, brightness: 0.16))
            }
            DisclosureGroup("Fine-tune", isExpanded: $fineTuneExpanded) {
                VStack(alignment: .leading, spacing: 10) {
                    slider("Warmth", $player.params.warmth)
                    slider("Brightness", $player.params.brightness)
                    slider("Motion", $player.params.motion)
                    slider("Density", $player.params.density)
                    slider("Space", $player.params.space)
                    slider("Pulse", $player.params.pulse)
                }
                .padding(.top, 6)
            }
            Button("Reset tone", action: player.resetParamsToModeDefault)
        }

        SettingsGroup("Saved mixes") {
            if let problem = player.presetsProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showingSaveMix {
                TextField("Mix name", text: $newPresetName)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("soundscape.tune.presetNameField")
                HStack(spacing: 10) {
                    Button("Save mix") {
                        player.saveCurrentPreset(name: newPresetName)
                        guard player.presetsProblem == nil else { return }
                        newPresetName = ""
                        showingSaveMix = false
                    }
                    .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("soundscape.tune.savePreset")
                    Button("Cancel") {
                        newPresetName = ""
                        showingSaveMix = false
                    }
                }
            } else {
                Button("Save current mix…", systemImage: "plus") {
                    showingSaveMix = true
                }
                .accessibilityIdentifier("soundscape.tune.showSavePreset")
            }

            ForEach(player.customPresets.filter { $0.own == nil }) { preset in
                Divider()
                HStack {
                    Button {
                        player.applyPreset(preset)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            if preset.moment != nil {
                                Label(preset.name, systemImage: "pin.fill")
                            } else {
                                Text(preset.name)
                            }
                            Text(preset.mode.title).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Menu {
                        Button("Delete mix", role: .destructive) { player.deletePreset(preset) }
                    } label: {
                        Label("Options for \(preset.name)", systemImage: "ellipsis.circle")
                    }
                    .labelStyle(.iconOnly)
                    .fixedSize()
                }
            }
        }

        SettingsGroup("Personalization") {
            Button("Learn this tone for \(player.mode.title)", action: player.saveSculptedPreference)
            let suggestion = player.personalSuggestion
            if suggestion.mode != player.mode && player.mode.anchor != .sleep {
                Button("Try \(suggestion.title)", systemImage: "wand.and.stars", action: player.applyPersonalSuggestion)
            }
            Text(suggestion.reason).font(.subheadline).foregroundStyle(.secondary)
            DisclosureGroup("Adaptive suggestions") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Auto-adapt", isOn: Binding(
                        get: { player.personalProfile.autoPersonalize },
                        set: { player.setAutoPersonalize($0) }
                    ))
                    Text(player.circadianPhaseName).font(.headline)
                    Text(player.circadianProfile.insight).foregroundStyle(.secondary)
                    if let health = player.healthSummary {
                        Text("\(health.recoveryState.rawValue) · \(health.recoveryScore)%")
                        LabeledContent("Sleep", value: health.lastSleepHours.map { String(format: "%.1f h", $0) } ?? "—")
                        LabeledContent("HRV", value: health.hrvMs.map { "\(Int($0.rounded())) ms" } ?? "—")
                        LabeledContent("Resting HR", value: health.restingHeartRate.map { "\(Int($0.rounded())) bpm" } ?? "—")
                    }
                    LabeledContent("Sessions", value: "\(player.personalProfile.totalSessions)")
                    if suggestion.isLearnedHabit {
                        Text("You often choose \(suggestion.title) at this time of day.")
                    }
                }
                .font(.subheadline)
                .padding(.top, 10)
            }
        }
    }

    private func tone(_ title: String, _ params: SoundscapeParams) -> some View {
        Button(title) { player.params = params }
    }

    private func slider(_ title: String, _ value: Binding<Double>) -> some View {
        SoundscapeParamSlider(title: title, value: value, tint: player.mode.accentColor)
    }
}

struct SoundscapeParamSlider: View {
    let title: String
    @Binding var value: Double
    let tint: Color
    var range: ClosedRange<Double> = 0...1

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.subheadline)
                Spacer()
                Text("\(Int((value * 100).rounded()))%")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
                .tint(tint)
                .accessibilityLabel(title)
        }
    }
}

#Preview("Tune Panel") {
    ScrollView { VStack { SoundscapeTunePanel(player: SoundscapePlayer()) } }
        .padding()
        .frame(width: 420)
        .preferredColorScheme(.dark)
}
