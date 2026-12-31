import SjelKit
import SoundscapeKit
import SwiftUI

/// Every sound as a picture, on the Sound tab. A tap plays it, and a tap on the one that plays pauses it.
public struct SoundTiles: View {
    private let player: SoundscapePlayer
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(player: SoundscapePlayer) { self.player = player }

    public var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xl) {
            if !player.ownSounds.isEmpty {
                group("My sounds") {
                    ForEach(player.ownSounds) { sound in
                        tile(sound.name, mode: sound.mode, scene: sound.own?.look.scene, selected: player.ownID == sound.id) { player.applyPreset(sound) }
                    }
                }
            }
            ForEach([SoundscapeAnchor.focus, .unwind, .nature]) { anchor in
                group(anchor.title) {
                    ForEach((anchor == .focus ? [.adaptive] : []) + anchor.branches) { mode in
                        tile(mode.title, mode: mode, scene: nil, selected: player.mode == mode && !player.isOwnSound) { player.mode = mode }
                            .accessibilityIdentifier("soundscape.tile.\(mode.rawValue)")
                            .contextMenu {
                                let pinned = player.isPinnedMode(mode)
                                Button(pinned ? "Unpin from widgets" : "Pin to widgets", systemImage: pinned ? "pin.slash" : "pin") {
                                    player.togglePinnedMode(mode)
                                }
                            }
                    }
                }
            }
        }
    }

    private func group(_ title: String, @ViewBuilder tiles: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 280 : 150), spacing: SjelSpacing.m)], spacing: SjelSpacing.m, content: tiles)
        }
    }

    private func tile(_ title: String, mode: SoundscapeMode, scene: MotionScene?, selected: Bool, choose: @escaping () -> Void) -> some View {
        SoundPicture(title: title, mode: mode, scene: scene ?? .original, selected: selected, plays: selected && player.isPlaying) {
            if selected {
                player.togglePlayPause()
            } else {
                choose()
                if !player.isPlaying { player.play() }
            }
        }
    }
}

/// A still picture of a sound with its name on it. It looks the same in light and dark mode.
struct SoundPicture: View {
    let title: String
    let mode: SoundscapeMode
    /// The original artwork is too fine for a tile, so it shows the scene that fits the sound.
    let scene: MotionScene
    let selected: Bool
    let plays: Bool
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var height = 104

    /// Another moment of the scene for each sound, so that two sounds with one scene differ.
    private var phase: Double {
        let index = SoundscapeMode.allCases.firstIndex(of: mode) ?? 0
        return (MotionField.stillPhase + Double(index) * 0.137).truncatingRemainder(dividingBy: 1)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous)
        Button(action: action) {
            MotionArtwork(look: MotionLook(scene: scene == .original ? .fitting(mode) : scene), mode: mode, dark: true,
                          field: MotionField(phase: phase, density: 0.35),
                          energy: 1, progress: nil, breathScale: nil, focus: nil)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(MotionArtwork.vividGround(mode))
                .overlay(alignment: .bottom) {
                    HStack(spacing: SjelSpacing.s) {
                        Text(title).font(.headline).lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        if selected { Image(systemName: plays ? "pause.fill" : "play.fill").font(.subheadline) }
                    }
                    .foregroundStyle(.white)
                    .padding(SjelSpacing.m)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                }
                .clipShape(shape)
                .overlay { if selected { shape.strokeBorder(mode.accentColor, lineWidth: 2.5) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(plays ? "Playing" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
