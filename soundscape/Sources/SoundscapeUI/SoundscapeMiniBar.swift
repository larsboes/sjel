import SoundscapeKit
import SjelKit
import SwiftUI

/// Isolates 15 Hz `visualSnapshot.rms` reads into a leaf view so parent containers
/// (`HomeView`, `MenuBarControlCenter`, `SoundscapeMiniBar`) never re-evaluate during playback.
public struct SoundscapeLiveOrb: View {
    let player: SoundscapePlayer

    public init(player: SoundscapePlayer) {
        self.player = player
    }

    public var body: some View {
        SoundscapeMiniOrb(
            mode: player.mode,
            isPlaying: player.isPlaying,
            rms: player.visualSnapshot.rms
        )
        .onAppear { player.beginVisualizing() }
        .onDisappear { player.endVisualizing() }
    }
}

/// Compact persistent mini-player bar for hosting inside Sjel when using other tools
/// (e.g. Mac sidebar footer or the iOS `.tabViewBottomAccessory`).
public struct SoundscapeMiniBar: View {
    @Bindable var player: SoundscapePlayer
    public let onOpen: () -> Void
    public var chromeStyle: ChromeStyle = .card

    public enum ChromeStyle: Sendable {
        case card
        case plain
    }

    public init(player: SoundscapePlayer, chromeStyle: ChromeStyle = .card, onOpen: @escaping () -> Void) {
        self.player = player
        self.chromeStyle = chromeStyle
        self.onOpen = onOpen
    }

    public var body: some View {
        let row = HStack(spacing: 10) {
            SoundscapeLiveOrb(player: player)
                .frame(width: 28, height: 28)
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(player.mode.title)
                        .font(.caption.weight(.semibold))
                    SoundscapeMiniSubtitle(player: player)
                }
                // A narrow sidebar cuts the end of a line. It never splits a word.
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("soundscape.mini.open")
            .help("Open Soundscape")

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.caption.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
            // A fill, not glass: the bar around it is glass.
            .background(player.mode.accentColor.opacity(player.isPlaying ? 0.35 : 0.14), in: .circle)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(player.isPlaying ? "Pause Soundscape" : "Play Soundscape")
        }

        Group {
            switch chromeStyle {
            case .card:
                row
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
            case .plain:
                row
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
            }
        }
    }

    static func formattedRemaining(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        if total < 60 {
            return "\(total)s left"
        }
        let mins = Int((Double(total) / 60.0).rounded(.up))
        return "\(mins)m left"
    }
}

/// Isolates 1 Hz `session.remainingSeconds` reads from `SoundscapeMiniBar.body`.
private struct SoundscapeMiniSubtitle: View {
    let player: SoundscapePlayer

    var body: some View {
        if let remaining = player.session.remainingSeconds {
            Text("\(SoundscapeMiniBar.formattedRemaining(remaining)) · \(player.session.phase(for: player.mode).label)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        } else {
            Text(player.isPlaying
                 ? (player.mode == .adaptive ? player.circadianPhaseName : player.mode.subtitle)
                 : "Paused")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
