import Foundation
import SjelKit

/// Arrivals of homelab legs, on this iPhone only. Sjel only reads the homelab trip, so its arrivals wait here until they have a home.
///
/// The file is not part of the trip copy: the answer 403 deletes the copy, and the arrivals stay.
struct ArrivalStore: Sendable {
    struct Arrival: Codable, Equatable {
        /// Only what a live source said.
        struct Live: Codable, Equatable {
            let delayMin: Int
            let cancelled: Bool
            let platform: String?
            let platformChanged: Bool
            let note: String?
        }

        let legID: String
        let tripID: String?
        let code: String
        let plannedDeparture: Date
        let plannedArrival: Date
        /// The live arrival, when a source gave one.
        let expectedArrival: Date?
        let arrivedAt: Date
        let live: Live?
        /// True once the homelab has it. An arrival from before has no value.
        var isSent: Bool?

        init(_ leg: BookedLeg, status: BookedLegLiveStatus?, arrivedAt: Date) {
            let status = status?.isLive == true ? status : nil
            legID = leg.id
            tripID = leg.tripID
            code = leg.code
            plannedDeparture = leg.departs
            plannedArrival = leg.arrives
            expectedArrival = status?.expectedArrival
            // Whole seconds, as the file holds them.
            self.arrivedAt = Date(timeIntervalSince1970: arrivedAt.timeIntervalSince1970.rounded(.down))
            live = status.map { Live(delayMin: $0.delayMin, cancelled: $0.cancelled, platform: $0.platform, platformChanged: $0.platformChanged, note: $0.note) }
        }
    }

    struct Unreadable: LocalizedError {
        var errorDescription: String? { "The arrival was not saved, because Sjel cannot read the earlier arrivals on this iPhone. The trip goes on." }
    }

    private struct Contents: Codable {
        var format = 1
        var arrivals: [Arrival] = []
    }

    static let phone = ArrivalStore(file: .applicationSupportDirectory.appending(path: "Arrivals/homelab-legs.json"))

    let file: URL

    func all() throws -> [Arrival] { try read().arrivals }

    /// Never replaces a file that it cannot read.
    func append(_ arrival: Arrival) throws {
        var contents = try read()
        contents.arrivals.append(arrival)
        try write(contents)
    }

    /// Sends the arrivals that the homelab does not have. Each one counts once there, so a lost answer does no harm.
    /// An arrival of a waiting ticket goes out after its ticket, because it needs the ID of the trip.
    func send(to server: URL?, tickets: [Ticket], transport: RecordStore.Send = { try await URLSession.shared.data(for: $0) }) async {
        guard let server, let all = try? all() else { return }
        let open = all.filter { $0.isSent != true }.compactMap { arrival in tickets.item(of: arrival.legID, tripID: arrival.tripID).map { (arrival, Body($0, arrival)) } }.prefix(200)
        guard !open.isEmpty else { return }
        var request = URLRequest(url: server.appending(path: "api/trips/arrivals"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Sjel")
        request.httpBody = try? JSONEncoder().encode(["arrivals": open.map(\.1)])
        guard let (data, response) = try? await transport(request), (response as? HTTPURLResponse)?.statusCode == 200,
              (try? JSONDecoder().decode([String: Int].self, from: data))?["saved"] != nil, var contents = try? read() else { return }
        // The file can have a new arrival by now.
        let sent = open.map(\.0)
        for index in contents.arrivals.indices where sent.contains(contents.arrivals[index]) { contents.arrivals[index].isSent = true }
        try? write(contents)
    }

    /// One entry of `POST /api/trips/arrivals`.
    private struct Body: Encodable {
        struct Live: Encodable {
            let delay_minutes: Int, cancelled: Bool, platform: String?, platform_changed: Bool, note: String?
            func encode(to encoder: any Encoder) throws {
                var box = encoder.container(keyedBy: Key.self)
                try box.encode(delay_minutes, forKey: .delay_minutes)
                try box.encode(cancelled, forKey: .cancelled)
                try box.encode(platform, forKey: .platform)
                try box.encode(platform_changed, forKey: .platform_changed)
                try box.encode(note, forKey: .note)
            }
            enum Key: CodingKey { case delay_minutes, cancelled, platform, platform_changed, note }
        }
        enum Key: CodingKey { case trip_id, item_id, code, arrived_at, planned_at, expected_at, live }
        let item: (tripID: String, itemID: String), arrival: Arrival

        init(_ item: (tripID: String, itemID: String), _ arrival: Arrival) { (self.item, self.arrival) = (item, arrival) }

        /// The web app wants a `null` for what nobody knows, and no missing field.
        func encode(to encoder: any Encoder) throws {
            var box = encoder.container(keyedBy: Key.self)
            try box.encode(item.tripID, forKey: .trip_id)
            try box.encode(item.itemID, forKey: .item_id)
            try box.encode(arrival.code, forKey: .code)
            try box.encode(arrival.arrivedAt.ISO8601Format(), forKey: .arrived_at)
            try box.encode(arrival.plannedArrival.ISO8601Format(), forKey: .planned_at)
            try box.encode(arrival.expectedArrival?.ISO8601Format(), forKey: .expected_at)
            try box.encode(arrival.live.map { Live(delay_minutes: $0.delayMin, cancelled: $0.cancelled, platform: $0.platform, platform_changed: $0.platformChanged, note: $0.note) }, forKey: .live)
        }
    }

    private func write(_ contents: Contents) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(contents)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func read() throws -> Contents {
        let data: Data
        do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return Contents() } catch { throw Unreadable() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let contents = try? decoder.decode(Contents.self, from: data), contents.format == 1 else { throw Unreadable() }
        return contents
    }
}
