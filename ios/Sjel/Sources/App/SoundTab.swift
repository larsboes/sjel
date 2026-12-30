import SwiftUI

struct SoundTab: View {
    let services: AppServices
    @Bindable var navigator: AppNavigator

    var body: some View {
        NavigationStack(path: $navigator.soundPath) {
            SoundscapeHomeView(soundscape: services.soundscape, sleep: services.sleep, arrivalMonitor: services.arrivalMonitor,
                               page: $navigator.soundscapePage, openPlayer: navigator.showPlayer)
                .navigationDestination(for: SoundPage.self) { _ in player }
        }
        .id(navigator.stacks[.soundscape])
    }

    private var player: SoundscapePlayerPage {
        SoundscapePlayerPage(soundscape: services.soundscape, sleep: services.sleep, page: $navigator.soundscapePage,
                             legs: services.trips.booked, onOpenHeadphoneAlarm: { navigator.sheet = .headphoneAlarm })
    }
}
