import SoundscapeKit
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The night display owns display preferences, not the sound or wake lifecycle.
public struct NightView: View {
    private let player: SoundscapePlayer
    private let night: SleepCycleController
    @AppStorage("soundscape.night.alwaysOn") private var alwaysOn = false
    @AppStorage("soundscape.night.dimDisplay") private var dimDisplay = false

    public init(player: SoundscapePlayer, night: SleepCycleController) {
        self.player = player
        self.night = night
    }

    public var body: some View {
        let status = Self.restStatus(dimmed: dimDisplay, phase: night.phase)
        Group {
            if let status {
                NightRestView(status: status) { dimDisplay = false }
            } else {
                NightControlsView(player: player, night: night, alwaysOn: $alwaysOn) { dimDisplay = true }
            }
        }
        .animation(nil, value: status != nil)
        .preferredColorScheme(.dark)
        .onAppear { syncIdleTimer() }
        .onChange(of: alwaysOn) { _, _ in syncIdleTimer() }
        .onChange(of: night.phase) { _, _ in syncIdleTimer() }
        .onDisappear {
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
        }
    }

    static func restStatus(dimmed: Bool, phase: SleepCycleController.Phase) -> LocalizedStringKey? {
        guard dimmed else { return nil }
        switch phase {
        case .windDown: return "Winding down"
        case .asleep: return "Sleep session"
        case .idle, .waking, .morning: return nil
        }
    }

    private func syncIdleTimer() {
        #if os(iOS)
        let activeNight = night.phase == .windDown || night.phase == .asleep || night.phase == .waking
        UIApplication.shared.isIdleTimerDisabled = alwaysOn && activeNight
        #endif
    }
}

private struct NightRestView: View {
    let status: LocalizedStringKey
    let reveal: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            TimelineView(.everyMinute) { context in
                Text(context.date, format: .dateTime.hour().minute())
                    .font(.largeTitle.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.52))
            }
            Text(status)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.48))

            Button(action: reveal) {
                Text("Show Night Controls")
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.60))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(minHeight: 44)
                    .background(.white.opacity(0.06), in: Capsule())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }
}
