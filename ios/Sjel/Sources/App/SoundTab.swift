import SwiftUI

struct SoundTab: View {
    let services: AppServices
    @Bindable var navigator: AppNavigator

    var body: some View {
        NavigationStack {
            SoundscapeHomeView(soundscape: services.soundscape, sleep: services.sleep, arrivalMonitor: services.arrivalMonitor,
                               player: player, showingPlayer: $navigator.showingSoundscapePlayer)
        }
    }

    private var player: SoundscapePlayerPage {
        SoundscapePlayerPage(soundscape: services.soundscape, sleep: services.sleep, page: $navigator.soundscapePage,
                             legs: services.trips.booked, onOpenHeadphoneAlarm: { navigator.sheet = .headphoneAlarm })
    }
}
