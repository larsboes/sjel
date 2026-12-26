import HomelabKit
import SjelKit
import SwiftUI

/// The homelab on one page: the jobs of the queue, the machines and the way to Minecraft.
struct HomelabPage: View {
    let services: AppServices

    var body: some View {
        SjelGroupPage(hour: TodayClock.hour) {
            HomelabQueueList(queue: services.queue, control: services.queueControl)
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
            async let machines: Void = HomelabStore.shared.refreshView()
            await services.queue.refresh()
            await machines
        }
    }
}
