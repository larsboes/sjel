import SoundscapeKit
import SjelKit
import SwiftUI

/// The scene of the sound that plays. The choice is saved for each sound.
struct ScenePicker: View {
    let player: SoundscapePlayer
    @ArtworkMoves private var moves
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .subheadline) private var tileWidth = 96

    private var look: Binding<MotionLook> {
        Binding(get: { player.look }, set: { player.look = $0 })
    }

    /// The original first, then the scene that suits the sound.
    static func order(for mode: SoundscapeMode) -> [MotionScene] {
        let fitting = MotionScene.fitting(mode)
        return [.original, fitting] + MotionScene.allCases.filter { $0 != .original && $0 != fitting }
    }

    var body: some View {
        SettingsGroup("Scene for \(player.soundTitle)") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 10)], spacing: 12) {
                ForEach(Self.order(for: player.mode)) { scene in
                    SceneTile(scene: scene, mode: player.mode, selected: look.wrappedValue.scene == scene) {
                        look.wrappedValue.scene = scene
                    }
                }
            }
            if scenePhase == .active, !moves {
                Text("The picture stands still while Reduce Motion or Low Power Mode is on.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        if look.wrappedValue.scene != .original {
            SettingsGroup("Motion") {
                slider("Density", look.density)
                slider("Speed", look.speed)
                slider("Warmth", look.warmth)
                slider("Reaction to sound", look.reaction)
            }
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>) -> some View {
        SoundscapeParamSlider(title: title, value: value, tint: player.mode.accentColor)
    }
}

/// A still picture of a scene over its name.
struct SceneTile: View {
    let scene: MotionScene
    let mode: SoundscapeMode
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
        Button(action: action) {
            VStack(spacing: 6) {
                picture
                    .frame(height: 72)
                    .frame(maxWidth: .infinity)
                    .background(MotionArtwork.ground(dark: colorScheme == .dark))
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(selected ? mode.accentColor : .primary.opacity(0.12), lineWidth: selected ? 2 : 1))
                Text(scene.title)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(scene.title) scene")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("soundscape.scene.\(scene.rawValue)")
    }

    @ViewBuilder
    private var picture: some View {
        let dark = colorScheme == .dark
        if scene == .original {
            SoundscapeArtwork(mode: mode, dark: dark, time: 0, energy: 1, reactive: false,
                              snapshot: AudioVisualSnapshot(), progress: nil, breathScale: nil, focus: nil)
        } else {
            MotionArtwork(look: MotionLook(scene: scene), mode: mode, dark: dark,
                          field: MotionField(phase: MotionField.stillPhase, density: 0.3),
                          energy: 1, progress: nil, breathScale: nil, focus: nil)
        }
    }
}
