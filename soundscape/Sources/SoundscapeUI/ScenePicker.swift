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

    /// The scene that suits the sound comes first.
    static func order(for mode: SoundscapeMode) -> [MotionScene] {
        let fitting = MotionScene.fitting(mode)
        return [fitting] + MotionScene.choices.filter { $0 != fitting }
    }

    var body: some View {
        let shown = look.wrappedValue.scene.shown(for: player.mode)
        SettingsGroup("Scene for \(player.soundTitle)") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 10)], spacing: 12) {
                ForEach(Self.order(for: player.mode)) { scene in
                    SceneTile(scene: scene, mode: player.mode, selected: shown == scene) { look.wrappedValue.scene = scene }
                }
            }
            if scenePhase == .active, !moves {
                Text("The picture stands still while Reduce Motion or Low Power Mode is on.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        if shown.isAdjustable {
            SettingsGroup("Motion") {
                slider("Density", look.density)
                slider("Speed", look.speed)
                slider("Warmth", look.warmth)
                slider("Reaction to sound", look.reaction)
            }
        }
        SettingsGroup("All sounds") {
            Button("Use \(shown.title) for all sounds", systemImage: "square.on.square") { player.setSceneOfAllModes(shown) }
                .accessibilityIdentifier("soundscape.scene.all")
            Button("Give each sound its own scene again", systemImage: "arrow.uturn.backward") { player.setSceneOfAllModes(.automatic) }
                .accessibilityIdentifier("soundscape.scene.reset")
            Text("Sounds that you made keep their scene.").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func slider(_ title: String, _ value: Binding<Double>) -> some View {
        SoundscapeParamSlider(title: title, value: value, tint: player.mode.accentColor)
    }
}

/// All scenes in one row on the artwork, so the big picture changes behind the finger.
struct SceneStrip: View {
    let player: SoundscapePlayer
    @ScaledMetric(relativeTo: .subheadline) private var tileWidth = 84

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: SjelSpacing.m) {
                ForEach(ScenePicker.order(for: player.mode)) { scene in
                    SceneTile(scene: scene, mode: player.mode, selected: player.look.scene.shown(for: player.mode) == scene) {
                        player.look.scene = scene
                    }
                    .frame(width: min(tileWidth, 130))
                }
            }
        }
        .scrollClipDisabled()
        .sensoryFeedback(.selection, trigger: player.look.scene)
    }
}

/// A still picture of a scene over its name.
struct SceneTile: View {
    let scene: MotionScene
    let mode: SoundscapeMode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
        Button(action: action) {
            VStack(spacing: 6) {
                ScenePicture(scene: scene, mode: mode)
                    .frame(height: 72)
                    .frame(maxWidth: .infinity)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(selected ? mode.accentColor : .primary.opacity(0.12), lineWidth: selected ? 2.5 : 1))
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
}

/// One still moment of a scene, small. It looks the same in light and dark mode.
struct ScenePicture: View {
    let scene: MotionScene
    let mode: SoundscapeMode
    var phase = MotionField.stillPhase

    var body: some View {
        let shown = scene.shown(for: mode)
        Group {
            if shown.isAdjustable {
                MotionArtwork(look: MotionLook(scene: shown), mode: mode, dark: true, field: MotionField(phase: phase, density: 0.35),
                              energy: 1, progress: nil, breathScale: nil, focus: nil)
            } else {
                SoundscapeArtwork(scene: shown, mode: mode, dark: true, time: phase * MotionPace.loop, energy: 1, reactive: false,
                                  snapshot: AudioVisualSnapshot(), progress: nil, breathScale: nil, focus: nil)
            }
        }
        .background(MotionArtwork.vividGround(mode))
    }
}
