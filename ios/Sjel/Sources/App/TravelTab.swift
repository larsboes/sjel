import SwiftUI

struct TravelTab: View {
    let services: AppServices
    @Bindable var navigator: AppNavigator
    @State private var showingPlaces = false

    var body: some View {
        NavigationStack {
            TransitView(trips: services.trips, tracker: services.tripTracker, reload: services.loadTrips,
                        onOpenBike: { navigator.showingBike = true },
                        onOpenPlaces: { showingPlaces = true })
                .navigationDestination(isPresented: $navigator.showingBike) {
                    VanMoofView(bike: services.bike, audioInUse: audioInUse)
                }
                .navigationDestination(isPresented: $showingPlaces) {
                    PlacesPage(store: Vault.records)
                }
        }
    }

    private var audioInUse: Bool {
        let soundscape = services.soundscape, night = services.sleep.phase
        return soundscape.isPlaying || soundscape.wakeChimeActive || soundscape.headphoneAlarmTargetDate != nil
            || (night != .idle && night != .morning)
    }
}
