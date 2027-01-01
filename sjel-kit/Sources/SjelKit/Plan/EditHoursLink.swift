import SwiftUI

/// Opens the page where the owner says when they work and have time. It is a page of the web app, so it needs the homelab.
struct EditHoursLink: View {
    @Environment(\.openURL) private var openURL
    let hours: SavedAnswerModel<PlanHours>?
    /// Runs first, so that a sheet can close.
    var leave: () -> Void = {}

    var body: some View {
        if hours?.hasServer == true {
            Button("Change My Hours", systemImage: SjelWebArea.hours.symbol) {
                leave()
                openURL(SjelRoute.web(.hours).url)
            }
            .accessibilityIdentifier("sjel.hours.edit")
        }
    }
}
