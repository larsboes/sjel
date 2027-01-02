import SjelKit
import SwiftUI

/// The one map: trips, films, places, events and people to stay with. The web page has the better map and every source.
/// Without the homelab, and in Native Only, the native map opens the records that the iPhone saved.
struct MapTab: View {
    let services: AppServices
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAway = Vault.webApp == nil
    private let choice = ScreenChoice.shared

    var body: some View {
        NavigationStack {
            if isAway || choice.isNativeOnly {
                SavedMapPage(services: services, openFullMap: Vault.webApp == nil || choice.isNativeOnly ? nil : { isAway = false })
            } else {
                SjelWebScreen(server: Vault.webApp, area: .world, record: Bindable(services.plan).chosenOnMap) { isAway = true }
                    .navigationTitle(SjelWebArea.world.title)
                    .toolbarTitleDisplayMode(.inline)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { isAway = Vault.webApp == nil }
        }
        // Back in Best of Both, the web map gets a new try.
        .onChange(of: choice.mix) { isAway = Vault.webApp == nil }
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
