import HomelabKit
import SjelKit
import SwiftUI

/// The homelab on one page: the machines and the way to Minecraft.
struct HomelabPage: View {
    var body: some View {
        SjelGroupPage(hour: TodayClock.hour) {
            HomelabMachines()
            SjelGroup {
                NavigationLink {
                    HomelabMinecraftPage().sjelBackdrop(hour: TodayClock.hour).navigationTitle("Minecraft").toolbarTitleDisplayMode(.inline)
                } label: { SjelGroupRow("Minecraft", systemImage: "gamecontroller") }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sjel.homelab.minecraft.open")
            }
        }
        .navigationTitle("Homelab")
        .toolbarTitleDisplayMode(.inline)
        .refreshable {
            await HomelabStore.shared.refreshView()
        }
    }
}
