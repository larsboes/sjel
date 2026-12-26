import Foundation
import SjelKit

/// How the iPhone fills the shared `TripModel`.
extension TripModel {
    convenience init() { self.init(store: Vault.trips) }

    /// Reads this iPhone and the vault. The saved trip shows before the vault answers.
    func load(vault: Vault) async {
        let root = vault.root
        await load { readsPlan in
            guard let root else { return Notes() }
            return await Task.detached(priority: .userInitiated) {
                (try? Vault.withAccess(root: root) { Notes.read(root: $0, readsPlan: readsPlan) }) ?? Notes()
            }.value
        }
    }
}

extension Vault {
    /// The trip of the web app, with its copy on this iPhone. Nil without the homelab's address.
    nonisolated static let trips: SavedAnswer<TripCopy>? = {
        #if DEBUG
        if let sample = TripFixture.store() { return sample }
        #endif
        return webApp.map { app in
            SavedAnswer<TripCopy>(server: app, folder: .applicationSupportDirectory.appending(path: "Trips/\(app.host() ?? "app")-\(app.port ?? 443)"))
        }
    }()
}

#if DEBUG
/// An invented homelab trip for UI tests and screenshots, with `--ui-testing --sample-trip <state>`.
enum TripFixture {
    static func store() -> SavedAnswer<TripCopy>? {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--ui-testing"), let index = args.firstIndex(of: "--sample-trip"), args.indices.contains(index + 1) else { return nil }
        let folder = URL.temporaryDirectory.appending(path: "sjel-ui-trip"), now = Date.now
        try? FileManager.default.removeItem(at: folder)
        let server: SampleTripServer
        switch args[index + 1] {
        case "next": server = SampleTripServer(.answers(status: 200, SampleTripServer.trip(startsIn: 5)))
        case "none": server = SampleTripServer(.answers(status: 200, Data(#"{"schema": 1, "saved_at": 1901275200000, "trip": null}"#.utf8)))
        case "first-offline": server = SampleTripServer(.down)
        case "denied": server = SampleTripServer(.answers(status: 403, Data()))
        case "offline":
            server = SampleTripServer(.down)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Always "yesterday". 30 hours are "2 days ago" until six in the morning.
            try? SampleTripServer.trip(savedAt: now.addingTimeInterval(-24 * 3600)).write(to: folder.appending(path: "trip.json"))
        default: server = SampleTripServer(.answers(status: 200, SampleTripServer.trip()))
        }
        return server.store(folder: folder)
    }
}
#endif
