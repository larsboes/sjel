import SjelKit
import SoundscapeKit
import SoundscapeUI
import SwiftUI

/// The Sound tab: the player card with its modes, and the headphone alarm.
struct SoundscapeHomeView: View {
    @Environment(\.colorScheme) private var colorScheme
    let soundscape: SoundscapePlayer
    let sleep: SleepCycleController
    let arrivalMonitor: ArrivalMonitor
    let player: SoundscapePlayerPage
    @Binding var showingPlayer: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                soundscapeHeroCard
                headphoneAlarmCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .sjelBackdrop(hour: TodayClock.hour)
        .navigationTitle("Sound")
        .toolbarTitleDisplayMode(.inlineLarge)
        .navigationDestination(isPresented: $showingPlayer) { player }
    }

    private var soundscapeHeroCard: some View {
        let suggestion = soundscape.personalSuggestion
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                NavigationLink {
                    player
                } label: {
                    HStack(spacing: 14) {
                        SoundscapeLiveOrb(player: soundscape)
                            .frame(width: 48, height: 48)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(sleep.phase == .idle ? soundscape.mode.title : "Sleep Night")
                                    .font(.headline)
                                if let health = soundscape.healthSummary {
                                    Text("\(health.recoveryState.rawValue) \(health.recoveryScore)%")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(soundscape.mode.accentColor.opacity(0.24), in: Capsule())
                                        .foregroundStyle(soundscape.mode.accentColor)
                                }
                            }
                            Text(homeSubtitle)
                                .font(.subheadline)
                                .foregroundStyle(SjelText.secondary)
                                .lineLimit(2)
                        }

                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("soundscape.home.open")

                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                        soundscape.togglePlayPause()
                    }
                } label: {
                    Image(systemName: soundscape.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3.weight(.semibold))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(soundscape.mode.accentColor.opacity(0.55)).interactive(), in: .circle)
                .accessibilityLabel(soundscape.isPlaying ? "Pause" : "Play")
            }

            if soundscape.isPlaying {
                SjelSoundscapePulse(isPlaying: true, accent: soundscape.mode.accentColor)
                    .transition(.opacity)
            }

            if suggestion.mode != soundscape.mode && sleep.phase == .idle {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        soundscape.applyPersonalSuggestion()
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "wand.and.stars")
                            .foregroundStyle(suggestion.mode.accentColor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("For you now: \(suggestion.title)")
                                .font(.caption.weight(.semibold))
                            Text(suggestion.reason)
                                .font(.caption2)
                                .foregroundStyle(SjelText.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: SjelRadius.card))
            }

            PlaybackProblem(player: soundscape)

            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(soundscape.quickModes) { mode in
                            quickModeChip(mode)
                        }
                    }
                }
            }
            .scrollClipDisabled()
        }
        .padding(16)
        // The mode colours one corner of the tile.
        .background(
            LinearGradient(colors: [colorScheme == .dark ? soundscape.mode.secondaryColor.opacity(0.5) : soundscape.mode.accentColor.opacity(0.18), .clear],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: .rect(cornerRadius: SjelRadius.tile, style: .continuous)
        )
        .sjelTileSurface()
    }

    private var headphoneAlarmCard: some View {
        NavigationLink {
            HeadphoneAlarmView(soundscape: soundscape, sleep: sleep, monitor: arrivalMonitor)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
                        .fill(soundscape.routeStatus.isHeadphones ? Color.green.opacity(0.18) : Color.orange.opacity(0.18))
                        .frame(width: 40, height: 40)
                    Image(systemName: "headphones")
                        .foregroundStyle(soundscape.routeStatus.isHeadphones ? .green : .orange)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Headphone Alarm")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(soundscape.routeStatus.isHeadphones ? "Headphones ready · \(soundscape.routeStatus.outputName)" : "No headphones connected")
                        .font(.subheadline)
                        .foregroundStyle(SjelText.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SjelText.secondary)
            }
            .padding(SjelSpacing.l)
            .sjelCardSurface()
        }
        .buttonStyle(.plain)
    }

    private func quickModeChip(_ mode: SoundscapeMode) -> some View {
        SjelChip(mode.title, systemImage: mode.systemImage, tint: mode.accentColor, isSelected: soundscape.mode == mode) {
            if mode == .sleep {
                player.page = .sleep
                showingPlayer = true
            } else {
                soundscape.mode = mode
                player.page = nil
            }
        }
    }

    private var homeSubtitle: String {
        switch sleep.phase {
        case .idle:
            if soundscape.isPlaying {
                let label = soundscape.mode == .adaptive ? soundscape.circadianPhaseName : soundscape.mode.subtitle
                return "\(label) · Playing"
            }
            return soundscape.healthSummary?.adaptiveInsight ?? "Tap to listen, or set up tonight's wake window"
        case .windDown, .asleep:
            return "Night running · alarm by \(sleep.plan?.windowEnd.formatted(date: .omitted, time: .shortened) ?? "")"
        case .waking: return "Alarm ringing"
        case .morning: return "Good morning"
        }
    }
}
