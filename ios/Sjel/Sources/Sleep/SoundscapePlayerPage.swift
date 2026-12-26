import SjelKit
import SoundscapeKit
import SoundscapeUI
import SwiftUI

/// The player page with tonight's sleep plan. The player card and `sjel://soundscape/sleep` open it.
struct SoundscapePlayerPage: View {
    let soundscape: SoundscapePlayer
    let sleep: SleepCycleController
    @Binding var page: SoundscapePage?
    let legs: [BookedLeg]
    let onOpenHeadphoneAlarm: () -> Void

    var body: some View {
        SoundscapeView(
            player: soundscape,
            night: sleep,
            page: $page,
            scrollsWhenNeeded: true,
            onOpenHeadphoneAlarm: onOpenHeadphoneAlarm,
            arrivalOptions: legs.map {
                SoundscapeArrival(id: $0.id, title: "\($0.code) → \($0.destination)", time: $0.arrives)
            }
        )
        .navigationTitle("Soundscape")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .scrollEdgeEffectHidden(true, for: .top)
    }
}
