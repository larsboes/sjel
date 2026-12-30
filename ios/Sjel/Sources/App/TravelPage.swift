import SjelKit
import SwiftUI

/// Trips, tickets, routes and the bike. The Library opens it.
struct TravelPage: View {
    let services: AppServices
    @Bindable var navigator: AppNavigator
    @State private var alarmLeg: BookedLeg?

    var body: some View {
        TransitView(trips: services.trips, tracker: services.tripTracker, reload: services.loadTrips,
                    onOpenBike: { navigator.libraryPath.append(.bike) },
                    onOpenArrivalAlarm: { alarmLeg = $0 })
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
