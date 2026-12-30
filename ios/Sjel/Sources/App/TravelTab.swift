import SjelKit
import SwiftUI

struct TravelTab: View {
    let services: AppServices
    @Bindable var navigator: AppNavigator
    @State private var showingPlaces = false
    @State private var alarmLeg: BookedLeg?

    var body: some View {
        NavigationStack {
            TransitView(trips: services.trips, tracker: services.tripTracker, reload: services.loadTrips,
                        onOpenBike: { navigator.showingBike = true },
                        onOpenExplore: { navigator.showingExplore = true },
                        onOpenPlaces: { showingPlaces = true },
                        onOpenArrivalAlarm: { alarmLeg = $0 })
                .navigationDestination(isPresented: $navigator.showingBike) {
                    VanMoofView(bike: services.bike, audioInUse: audioInUse)
                }
                .navigationDestination(isPresented: $navigator.showingExplore) {
                    ExplorePage(model: services.explore, trips: services.trips, tracker: services.tripTracker, chosen: Bindable(services.plan).chosenOnMap)
                }
                .navigationDestination(isPresented: $showingPlaces) {
                    PlacesPage(store: Vault.records).webPage(.places)
                }
                .sheet(item: $alarmLeg) { leg in
                    NavigationStack {
                        HeadphoneAlarmView(soundscape: services.soundscape, sleep: services.sleep,
                                           monitor: services.arrivalMonitor, trackedLeg: leg)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Done") { alarmLeg = nil }
                                }
                            }
                    }
                }
        }
    }

    private var audioInUse: Bool {
        let soundscape = services.soundscape, night = services.sleep.phase
        return soundscape.isPlaying || soundscape.wakeChimeActive || soundscape.headphoneAlarmTargetDate != nil
            || (night != .idle && night != .morning)
    }
}
