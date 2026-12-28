import RoomPlan
import RoomsKit
import SjelKit
import SwiftUI

/// What the Library lists from the vault. The shell loads it when the app starts and when the vault changes.
@MainActor @Observable
final class VaultContents {
    private(set) var flats: [String] = []
    private(set) var inboxCount: Int?
    private(set) var newestInboxTitle: String?
    @ObservationIgnored private var lastIndexedFlats: [String]?

    func reload(_ vault: Vault) {
        Task {
            async let loadedFlats = vault.flatsAsync()
            async let loadedInbox = vault.inboxSummaryAsync()
            let (f, inbox) = await (loadedFlats, loadedInbox)
            flats = f
            inboxCount = inbox.count
            newestInboxTitle = inbox.newestTitle
            if lastIndexedFlats != f {
                lastIndexedFlats = f
                SjelSpotlight.indexFlats(f)
            }
            await vault.gear.load()
        }
    }
}

/// Shown while no vault is chosen or it cannot be read.
struct VaultChoice: View {
    @Environment(Vault.self) private var vault
    @Binding var picking: Bool

    var body: some View {
        SjelCard {
            SjelRow(vault.root?.lastPathComponent ?? "No vault chosen",
                    detail: vault.lastError ?? "Choose the folder of your Obsidian vault. Notes, rooms and gear are saved there.",
                    systemImage: vault.lastError == nil ? "folder" : "exclamationmark.triangle", tint: vault.lastError == nil ? .accentColor : .orange)
            Button { picking = true } label: { Text("Choose Vault").frame(maxWidth: .infinity) }.buttonStyle(.sjelProminent)
        }
    }
}

/// A scrolling page of cards about the vault. Without a vault it only says so, because the Library has the button to choose one.
private struct VaultPage<Content: View>: View {
    @Environment(Vault.self) private var vault
    let title: String
    let present: (AppSheet) -> Void
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SjelSpacing.m) {
                if vault.root == nil {
                    ContentUnavailableView("No Vault Chosen", systemImage: "folder", description: Text("Choose your vault in the Library."))
                } else {
                    content
                }
            }
            .padding(SjelSpacing.l)
        }
        .sjelBackdrop(hour: TodayClock.hour)
        .navigationTitle(title)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { CaptureMenu(present: present) } }
    }
}

/// One card that opens a page.
@MainActor private func linkCard(_ title: String, detail: String, systemImage: String, @ViewBuilder destination: @escaping () -> some View) -> some View {
    NavigationLink(destination: destination) {
        SjelCard { SjelRow(title, detail: detail, systemImage: systemImage) { SjelChevron() } }
    }
    .buttonStyle(.plain)
}

/// The same screen as Photo & Scan in the Capture menu.
@MainActor private func captureCard(_ detail: String, present: @escaping (AppSheet) -> Void) -> some View {
    Button { present(.capture) } label: {
        SjelCard { SjelRow("Photo & Scan", detail: detail, systemImage: "camera.viewfinder") { SjelChevron() } }
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("sjel.vault.capture")
}

/// The rooms of the web app, with the plan, the 3D model and the layouts. New scans and "Will it fit?" are on this iPhone.
struct RoomsPage: View {
    /// Nil in a test and in a build without the address. Then the scans on this iPhone are the whole page.
    let server: URL?
    let contents: VaultContents
    let present: (AppSheet) -> Void

    var body: some View {
        if let server {
            SjelWebScreen(server: server, path: "rooms")
                .navigationTitle("Rooms")
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        NavigationLink { ScannedRoomsPage(contents: contents, present: present) } label: { Label("Scans on This iPhone", systemImage: "cube.transparent") }
                            .accessibilityIdentifier("sjel.rooms.scans")
                        CaptureMenu(present: present)
                    }
                }
        } else {
            ScannedRoomsPage(contents: contents, present: present)
        }
    }
}

/// The flats in the vault with their floor plans and scans, also before the web app has them.
private struct ScannedRoomsPage: View {
    @Environment(Vault.self) private var vault
    let contents: VaultContents
    let present: (AppSheet) -> Void

    var body: some View {
        VaultPage(title: "Rooms", present: present) {
            captureCard("Scan a room, or photograph what is in it.", present: present)
            if !RoomCaptureSession.isSupported {
                Label { Text("Room scans need an iPhone with LiDAR. Saved floor plans still open.") } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                .font(.subheadline)
            }
            if contents.flats.isEmpty {
                ContentUnavailableView(
                    "No Flats Found",
                    systemImage: "house",
                    description: Text("Add a flat folder under Areas/Housing in your vault to save room scans.")
                )
            } else {
                ForEach(contents.flats, id: \.self) { flat in
                    linkCard(flat, detail: "Floor plans, scans and \u{201C}Will it fit?\u{201D}", systemImage: "cube.transparent") {
                        FlatRoomsHubView(flat: flat)
                    }
                }
            }
        }
        .refreshable { contents.reload(vault) }
    }
}

/// The ways into the gear: photos, the gallery and 3D scans.
struct GearPage: View {
    @Environment(Vault.self) private var vault
    let present: (AppSheet) -> Void
    @State private var itemFilter = ""
    @State private var scanListExpanded = false

    var body: some View {
        VaultPage(title: "Gear", present: present) {
            captureCard("Photograph items, shelves, receipts and codes. Sjel sorts them.", present: present)
            linkCard("All Gear", detail: "Search, filter, and set the room and shelf.", systemImage: "square.grid.2x2") { GearGalleryView() }
            SjelCard {
                DisclosureGroup(isExpanded: $scanListExpanded) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        TextField("Filter items", text: $itemFilter)
                            .textFieldStyle(.roundedBorder)
                            .padding(.vertical, SjelSpacing.s)
                        ForEach(filteredItems, id: \.self) { item in
                            NavigationLink { ObjectScanView(item: item) } label: {
                                HStack {
                                    Text(item).foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "arkit").foregroundStyle(SjelText.secondary).accessibilityHidden(true)
                                }
                                .frame(minHeight: 44)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                        if allFilteredItems.count > filteredItems.count {
                            Text("Showing \(filteredItems.count) of \(allFilteredItems.count). Filter to find the rest.")
                                .font(.footnote).foregroundStyle(SjelText.secondary).padding(.top, SjelSpacing.s)
                        }
                    }
                    .font(.subheadline)
                } label: {
                    Text("3D Scan an Existing Item (\(vault.gear.items.count))").font(.headline).foregroundStyle(.primary)
                }
            }
        }
        .refreshable { await vault.gear.load() }
    }

    private var allFilteredItems: [String] {
        vault.gear.items.map(\.name).filter { itemFilter.isEmpty || $0.localizedCaseInsensitiveContains(itemFilter) }
    }

    private var filteredItems: [String] {
        Array(allFilteredItems.prefix(30))
    }
}
