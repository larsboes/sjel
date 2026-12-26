import SjelKit
import SwiftUI

struct TodayTab: View {
    @Bindable var services: AppServices
    @Bindable var navigator: AppNavigator
    let open: (SjelRoute) -> Void

    var body: some View {
        NavigationStack {
            TodayView(
                soundscape: services.soundscape, sleep: services.sleep, reflect: services.reflect, contents: services.vaultContents,
                board: services.board, queue: services.queue, ticks: services.ticks, answers: services.answers, knowsTrips: services.knowsTrips, saved: services.savedToday,
                completedMode: $services.completedMode, picking: $navigator.pickingVault, page: $navigator.todayPage,
                open: open, present: { navigator.sheet = $0 }, refresh: services.refreshToday
            )
        }
    }
}
