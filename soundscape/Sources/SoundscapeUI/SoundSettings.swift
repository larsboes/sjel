import SoundscapeKit
import SwiftUI

struct SoundSettings: View {
    @Bindable var player: SoundscapePlayer
    let arrivals: [SoundscapeArrival]

    @ViewBuilder var body: some View {
        switch player.mode {
        case .relax, .meditate, .nightSky:
            breathing
            if !player.isOwnSound { layers }
        // The own sound has its own mixer. Only the breathing guide works with it too.
        case _ where player.isOwnSound:
            EmptyView()
        case .focus, .binaural, .study, .energize, .cafe:
            pulse
            if player.mode == .study || player.mode == .cafe { layers }
        case .brownNoise, .transit:
            if player.mode == .transit {
                SettingsGroup("Arrival") { TransitControls(player: player, arrivals: arrivals) }
            }
            SettingsGroup("Noise") {
                Picker("Color", selection: $player.layerMix.noiseSpectrum) {
                    ForEach(NoiseSpectrum.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                Text(player.layerMix.noiseSpectrum.detail).font(.subheadline).foregroundStyle(.secondary)
            }
        case .rain, .ocean, .forest, .fireplace:
            SettingsGroup("Texture") {
                if let detail = NatureDetail(mode: player.mode) {
                    Toggle(detail.title, isOn: Binding(
                        get: { player.layerMix.detail == detail },
                        set: { player.layerMix.detail = $0 ? detail : nil }
                    ))
                    .accessibilityIdentifier("soundscape.detail.\(detail.rawValue)")
                }
                if player.routeStatus.isHeadphones {
                    Toggle("Spatial audio", isOn: $player.spatialAudioEnabled)
                }
                Menu("Apply a blend") {
                    Button("Stormy Cabin") {
                        var mix = player.baseMix
                        mix.rain = 0.68
                        mix.fire = 0.45
                        mix.thunder = 0.42
                        mix.harmonics = 0.35
                        apply(mix)
                    }
                    Button("Zen Garden") {
                        var mix = player.baseMix
                        mix.wind = 0.45
                        mix.chimes = 0.55
                        mix.droplets = 0.48
                        mix.harmonics = 0.65
                        apply(mix)
                    }
                }
            }
            layers
        case .adaptive, .sleep, .bedside:
            EmptyView()
        }
    }

    private func apply(_ recipe: SoundscapeLayerMix) {
        var mix = recipe
        mix.detail = player.layerMix.detail
        mix.isCustomActive = true
        player.layerMix = mix
    }

    private var breathing: some View {
        SettingsGroup("Breathing") {
            Toggle("Guided breathing", isOn: $player.meditation.enabled)
                .accessibilityIdentifier("soundscape.breath.enabled")
            if player.meditation.enabled {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    let pattern = Picker("Pattern", selection: $player.meditation.pattern) {
                        ForEach(BreathPattern.allCases) { pattern in
                            Text(pattern.title).tag(pattern)
                        }
                    }
                    #if os(macOS)
                    HStack {
                        Text("Pattern")
                        Spacer()
                        Menu(player.meditation.pattern.title) { pattern.pickerStyle(.inline) }
                            .fixedSize()
                            .accessibilityLabel("Pattern")
                            .accessibilityValue(player.meditation.pattern.title)
                    }
                    #else
                    pattern.pickerStyle(.menu)
                    #endif
                    Text(player.meditation.pattern.subtitle)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Toggle("Bowl at each phase", isOn: $player.meditation.phaseCuesEnabled)
                SettingsPicker(title: "Interval bell", value: $player.meditation.intervalBellMinutes) {
                    Text("Off").tag(0)
                    Text("5 min").tag(5)
                    Text("10 min").tag(10)
                }
                Text("The interval bell plays only during timed Meditate sessions.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var pulse: some View {
        SettingsGroup("Rhythm") {
            Picker("AM pulse", selection: $player.layerMix.amPreset) {
                ForEach(AmplitudeModulationPreset.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
        }
        SettingsGroup("Headphones") {
            Toggle("Binaural beats", isOn: $player.layerMix.binauralEnabled)
            if !player.routeStatus.isStereoHeadphones {
                Text("This layer stays silent until you connect stereo headphones.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if player.layerMix.binauralEnabled {
                SoundscapeParamSlider(title: "Level", value: $player.layerMix.binauralLevel, tint: player.mode.accentColor)
                VStack(alignment: .leading, spacing: 5) {
                    Text(String(format: "Beat %.1f Hz · Carrier %d Hz", player.layerMix.binauralBeatHz,
                                Int(player.layerMix.binauralCarrierHz)))
                        .font(.subheadline.monospacedDigit())
                    Slider(value: $player.layerMix.binauralBeatHz, in: 1...20, step: 0.5)
                        .accessibilityLabel("Beat in hertz")
                }
            }
        }
    }

    private enum Layer: String, CaseIterable {
        case rain = "Rain", thunder = "Thunder", fire = "Hearth", ocean = "Ocean"
        case wind = "Wind", droplets = "Droplets", chimes = "Chimes", noise = "Noise bed"

        var level: WritableKeyPath<SoundscapeLayerMix, Double> {
            switch self {
            case .rain: \.rain
            case .thunder: \.thunder
            case .fire: \.fire
            case .ocean: \.ocean
            case .wind: \.wind
            case .droplets: \.droplets
            case .chimes: \.chimes
            case .noise: \.brownNoise
            }
        }
    }

    private var layers: some View {
        let active = Layer.allCases.filter { player.layerMix.isCustomActive && player.layerMix[keyPath: $0.level] > 0 }
        return SettingsGroup("Layers") {
            Menu("Add layer", systemImage: "plus") {
                ForEach(Layer.allCases.filter { !active.contains($0) }, id: \.self) { layer in
                    Button(layer.rawValue) {
                        player.seedCustomMixFromCurrentModeIfNeeded()
                        if player.layerMix[keyPath: layer.level] == 0 {
                            player.layerMix[keyPath: layer.level] = 0.48
                        }
                    }
                }
            }
            .disabled(active.count == Layer.allCases.count)
            ForEach(active, id: \.self) { layer in
                HStack {
                    SoundscapeParamSlider(title: layer.rawValue, value: $player.layerMix[dynamicMember: layer.level],
                                          tint: player.mode.accentColor)
                    Button {
                        player.layerMix[keyPath: layer.level] = 0
                    } label: {
                        Image(systemName: "minus.circle").frame(width: 36, height: 40)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(layer.rawValue)")
                }
            }
            if player.layerMix.isCustomActive {
                Divider()
                SoundscapeParamSlider(title: "Harmonics", value: $player.layerMix.harmonics, tint: player.mode.accentColor)
                Button("Reset blend") { player.layerMix.isCustomActive = false }
            }
        }
    }
}
