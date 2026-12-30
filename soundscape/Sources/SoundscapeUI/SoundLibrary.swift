import SoundscapeKit
import SjelKit
import SwiftUI

/// The library replaces the canvas while open. Only a choice changes the player.
struct SoundLibrary: View {
    let player: SoundscapePlayer
    let night: SleepCycleController
    let trailingInset: CGFloat
    /// After a choice. **Done** calls `close` and changes nothing.
    let choose: () -> Void
    /// After a tap on **New sound**.
    let create: () -> Void
    let close: () -> Void
    @ScaledMetric(relativeTo: .body) private var tileWidth = 144

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Sound library").font(.title2.weight(.semibold))
                Spacer()
                Button("Done", action: close)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("soundscape.library.close")
            }
            .padding(.trailing, trailingInset)
            .padding(.vertical, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(SoundscapeAnchor.allCases) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            if group != .adaptive {
                                Text(group.title)
                                    .font(.headline)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            if group == .sleep {
                                NightSoundGrid(player: player, night: night, onSelect: choose)
                            } else {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 10)], spacing: 10) {
                                    ForEach(group.libraryModes) { mode in
                                        modeTile(mode)
                                    }
                                }
                            }
                        }
                        // The own sounds follow Adaptive, before the sounds of the library.
                        if group == .adaptive {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("My sounds")
                                    .font(.headline)
                                    .accessibilityAddTraits(.isHeader)
                                OwnSoundGrid(player: player, choose: choose, create: create)
                            }
                        }
                    }
                }
                .padding(.bottom, 24)
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: 760)
    }

    private func modeTile(_ mode: SoundscapeMode) -> some View {
        let pinned = player.isPinnedMode(mode)
        let pinTitle = pinned ? "Unpin from widgets" : "Pin to widgets"
        return SoundTile(
            title: mode.title, symbol: mode.systemImage, tint: mode.accentColor,
            selected: mode == player.mode && !player.isOwnSound, pinned: pinned
        ) {
            player.mode = mode
            choose()
        }
        .accessibilityIdentifier("soundscape.mode.\(mode.rawValue)")
        .accessibilityAction(named: Text(pinTitle)) { player.togglePinnedMode(mode) }
        .contextMenu {
            Button(pinTitle, systemImage: pinned ? "pin.slash" : "pin") { player.togglePinnedMode(mode) }
        }
    }
}

struct NightSoundGrid: View {
    let player: SoundscapePlayer
    let night: SleepCycleController
    var onSelect: () -> Void = {}
    @ScaledMetric(relativeTo: .body) private var tileWidth = 144

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth), spacing: 10)], spacing: 10) {
            ForEach(NightSound.allCases) { sound in
                SoundTile(
                    title: sound.title, symbol: sound.systemImage, tint: nightAccent,
                    selected: player.mode.anchor == .sleep && night.sound == sound
                ) {
                    night.sound = sound
                    sound.apply(to: player)
                    onSelect()
                }
                .accessibilityIdentifier("soundscape.night.\(sound.rawValue)")
            }
        }
    }
}

struct SoundTile: View {
    let title: String
    let symbol: String
    let tint: Color
    let selected: Bool
    var pinned = false
    /// Leaves the top corner free for a menu.
    var menuSpace = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundStyle(tint)
                    Spacer()
                    if pinned {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary)
                    }
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                    }
                    if menuSpace { Color.clear.frame(width: 22, height: 1) }
                }
                Text(title)
                    .font(.body.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: SjelRadius.card)
                    .fill(LinearGradient(
                        colors: [tint.opacity(selected ? 0.38 : 0.15), .white.opacity(0.045)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
            }
            .overlay {
                RoundedRectangle(cornerRadius: SjelRadius.card)
                    .strokeBorder(selected ? tint : .white.opacity(0.08), lineWidth: selected ? 1.5 : 1)
            }
            .contentShape(.rect(cornerRadius: SjelRadius.card))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(pinned ? "Pinned" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
