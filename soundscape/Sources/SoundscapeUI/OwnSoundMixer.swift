import SoundscapeKit
import SjelKit
import SwiftUI

/// The parts of the own sound that plays. A part shows its own choices only while it sounds.
struct OwnSoundMixer: View {
    @Bindable var player: SoundscapePlayer
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        if let sound = $player.own.whilePresent() {
            SettingsGroup("Parts") {
                level("Tone", sound.tone)
                if sound.wrappedValue.tone > 0 { pitch(sound.pitch) }
                Divider()
                level("Pad", sound.pad)
                if sound.wrappedValue.pad > 0 {
                    level("Warmth", sound.warmth)
                    choice("Opens slowly", sound.opening) {
                        ForEach(OwnSound.openingChoices, id: \.self) { minutes in
                            Text(minutes == 0 ? "Off" : "\(minutes) min").tag(minutes)
                        }
                    }
                }
                Divider()
                level("Noise", sound.noise)
                if sound.wrappedValue.noise > 0 {
                    choice("Colour", sound.noiseColor) { ForEach(NoiseSpectrum.allCases) { Text($0.title).tag($0) } }
                }
                Divider()
                level("Nature", sound.natureLevel)
                if sound.wrappedValue.natureLevel > 0 {
                    choice("Place", sound.nature) { ForEach(OwnSound.Nature.allCases) { Text($0.title).tag($0) } }
                }
                Divider()
                level("Rhythm", sound.rhythm)
            }
            if player.ownHasChanges { saving }
        }
    }

    private func level(_ title: String, _ value: Binding<Double>) -> some View {
        SoundscapeParamSlider(title: title, value: value, tint: player.mode.accentColor)
    }

    private func choice<Value: Hashable>(_ title: String, _ value: Binding<Value>, @ViewBuilder _ options: () -> some View) -> some View {
        HStack {
            Text(title).accessibilityHidden(true)
            Spacer()
            Picker(title, selection: value, content: options)
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
        }
        .font(.subheadline)
    }

    /// Whole semitones, so the tone fits other music and the pad stays in tune with it.
    private func pitch(_ hertz: Binding<Double>) -> some View {
        let note = Binding(get: { Self.semitone(of: hertz.wrappedValue) }, set: { hertz.wrappedValue = Self.hertz(of: $0) })
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Pitch")
                Spacer()
                Text("\(Self.noteName(of: hertz.wrappedValue)) · \(Int(hertz.wrappedValue.rounded())) Hz")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            Slider(value: note, in: 0...24, step: 1)
                .tint(player.mode.accentColor)
                .accessibilityLabel("Pitch")
                .accessibilityValue(Self.noteName(of: hertz.wrappedValue))
        }
    }

    /// Semitones above the lowest pitch, A2.
    static func semitone(of hertz: Double) -> Double {
        (12 * log2(hertz / OwnSound.pitchRange.lowerBound)).rounded()
    }

    static func hertz(of semitone: Double) -> Double {
        OwnSound.pitchRange.lowerBound * pow(2, semitone / 12)
    }

    static func noteName(of hertz: Double) -> String {
        let names = ["A", "A♯", "B", "C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯"]
        let semitone = min(max(Int(semitone(of: hertz)), 0), 24)
        // The octave number changes at C, three semitones above A.
        return "\(names[semitone % 12])\(2 + (semitone + 9) / 12)"
    }

    private var saving: some View {
        SettingsGroup("Save") {
            if let problem = player.presetsProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if player.ownID != nil {
                Button("Save changes to \(player.soundTitle)", systemImage: "checkmark", action: player.saveOwnChanges)
                    .accessibilityIdentifier("soundscape.own.saveChanges")
            }
            Button(player.ownID == nil ? "Save sound…" : "Save as a new sound…", systemImage: "plus") {
                name = ""
                naming = true
            }
            .accessibilityIdentifier("soundscape.own.showSave")
        }
        // An alert stays above the keyboard. A field at the end of the list hides its own Save button.
        .alert("Name this sound", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { player.saveCurrentPreset(name: name) }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// The own sounds in the library, with a tile for a new one.
struct OwnSoundGrid: View {
    let player: SoundscapePlayer
    let choose: () -> Void
    let create: () -> Void
    @ScaledMetric(relativeTo: .body) private var tileWidth = 144
    @State private var renamed: SoundscapeCustomPreset?
    @State private var deleted: SoundscapeCustomPreset?
    @State private var name = ""

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 10)], spacing: 10) {
            ForEach(player.ownSounds) { sound in
                SoundTile(title: sound.name, symbol: "slider.vertical.3", tint: sound.mode.accentColor,
                          selected: player.ownID == sound.id, menuSpace: true) {
                    player.applyPreset(sound)
                    choose()
                }
                .overlay(alignment: .topTrailing) {
                    Menu { actions(for: sound) } label: {
                        Label("Options for \(sound.name)", systemImage: "ellipsis")
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .menuIndicator(.hidden)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .contextMenu { actions(for: sound) }
            }
            SoundTile(title: "New sound", symbol: "plus", tint: .secondary, selected: false, action: create)
                .accessibilityIdentifier("soundscape.own.new")
        }
        .alert("Rename sound", isPresented: isPresent($renamed), presenting: renamed) { sound in
            TextField("Name", text: $name)
            Button("Rename") { player.renamePreset(sound, to: name) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete \(deleted?.name ?? "sound")?", isPresented: isPresent($deleted), titleVisibility: .visible,
                            presenting: deleted) { sound in
            Button("Delete", role: .destructive) { player.deletePreset(sound) }
        } message: { _ in Text("This also removes it from your other devices.") }
    }

    @ViewBuilder
    private func actions(for sound: SoundscapeCustomPreset) -> some View {
        Button("Rename…", systemImage: "pencil") {
            name = sound.name
            renamed = sound
        }
        Button("Duplicate", systemImage: "plus.square.on.square") { player.duplicatePreset(sound) }
        Button("Delete…", systemImage: "trash", role: .destructive) { deleted = sound }
    }

    private func isPresent(_ item: Binding<SoundscapeCustomPreset?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}
