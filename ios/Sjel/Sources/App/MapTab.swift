import SjelKit
import SwiftUI

/// The one map: trips, films, places, events and people to stay with. The web page has the better map and every source.
/// Without the homelab the native map opens the records that the iPhone saved.
struct MapTab: View {
    let services: AppServices
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAway = Vault.webApp == nil
    /// A record that another screen wants to show here.
    @State private var record: String?

    var body: some View {
        NavigationStack {
            if isAway {
                SavedMapPage(services: services, openFullMap: Vault.webApp == nil ? nil : { isAway = false })
            } else {
                SjelWebScreen(server: Vault.webApp, area: .world, record: record) { isAway = true }
                    .navigationTitle(SjelWebArea.world.title)
                    .toolbarTitleDisplayMode(.inline)
                    .id(record)
                    .onAppear(perform: take)
                    .onChange(of: services.plan.chosenOnMap) { take() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { isAway = Vault.webApp == nil }
        }
    }

    private func take() {
        guard let chosen = services.plan.chosenOnMap else { return }
        services.plan.chosenOnMap = nil
        record = chosen
    }
}

/// The native map of the saved records. It works without a connection and reviews film links.
struct SavedMapPage: View {
    let services: AppServices
    var openFullMap: (() -> Void)?

    var body: some View {
        ExplorePage(model: services.explore, trips: services.trips, tracker: services.tripTracker, chosen: Bindable(services.plan).chosenOnMap,
                    openFullMap: openFullMap)
    }
}
