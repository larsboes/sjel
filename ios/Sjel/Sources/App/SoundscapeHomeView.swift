import SjelKit
import SoundscapeKit
import SoundscapeUI
import SwiftUI

/// The Sound tab: the artwork of the sound with Play, tonight, and every sound as a picture.
struct SoundscapeHomeView: View {
    let soundscape: SoundscapePlayer
    let sleep: SleepCycleController
    let arrivalMonitor: ArrivalMonitor
    /// Opens the player page. Nil shows Listen.
    let openPlayer: (SoundscapePage?) -> Void
    @State private var showsArtwork = true

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                SoundStage(player: soundscape, title: sleep.phase == .idle ? soundscape.soundTitle : "Sleep Night", detail: detail,
                           suggests: sleep.phase == .idle, isShown: $showsArtwork) {
                    openPlayer(sleep.phase == .idle ? nil : .sleep)
                }
                VStack(spacing: SjelSpacing.xl) {
                    VStack(spacing: SjelSpacing.m) {
                        PlaybackProblem(player: soundscape)
                        tonight
                    }
                    SoundTiles(player: soundscape)
                }
                .padding(SjelSpacing.l)
            }
        }
        .ignoresSafeArea(edges: .top)
        .sjelBackdrop(hour: TodayClock.hour)
        .navigationTitle("Sound")
        .navigationBarTitleDisplayMode(.inline)
        // The artwork carries the name of the sound. The page says its own name once that is gone.
        .toolbar { ToolbarItem(placement: .principal) { Text("Sound").font(.headline).opacity(showsArtwork ? 0 : 1) } }
        .toolbarBackgroundVisibility(showsArtwork ? .hidden : .automatic, for: .navigationBar)
        .toolbarColorScheme(showsArtwork ? .dark : nil, for: .navigationBar)
        .scrollEdgeEffectHidden(showsArtwork, for: .top)
    }

    private var tonight: some View {
        SjelCard {
            TonightRow(player: soundscape, night: sleep) { openPlayer(.sleep) }
            // Without headphones the alarm waits in the player, under Alarm.
            if soundscape.routeStatus.isHeadphones || soundscape.headphoneAlarmTargetDate != nil || arrivalMonitor.isMonitoring {
                Divider()
                headphoneAlarm
            }
        }
    }

    private var headphoneAlarm: some View {
        NavigationLink {
            HeadphoneAlarmView(soundscape: soundscape, sleep: sleep, monitor: arrivalMonitor)
        } label: {
            HStack(spacing: SjelSpacing.m) {
                Image(systemName: "headphones")
                    .foregroundStyle(.green)
                    .frame(width: 40, height: 40)
                    .background(.green.opacity(0.18), in: .rect(cornerRadius: SjelRadius.inset))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Headphone Alarm").font(.headline)
                    Text(headphoneText).font(.subheadline).foregroundStyle(SjelText.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(SjelText.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("soundscape.home.headphones")
    }

    private var headphoneText: String {
        if let target = soundscape.headphoneAlarmTargetDate { return "Wakes you at \(target.formatted(date: .omitted, time: .shortened))" }
        return arrivalMonitor.isMonitoring ? "Wakes you on arrival" : soundscape.routeStatus.outputName
    }

    private var detail: String {
        switch sleep.phase {
        case .idle:
            soundscape.isPlaying ? soundscape.soundSubtitle : soundscape.healthSummary?.adaptiveInsight ?? soundscape.soundSubtitle
        case .windDown, .asleep: "Alarm by \(sleep.plan?.windowEnd.formatted(date: .omitted, time: .shortened) ?? "")"
        case .waking: "Alarm rings"
        case .morning: "Good morning"
        }
    }
}
