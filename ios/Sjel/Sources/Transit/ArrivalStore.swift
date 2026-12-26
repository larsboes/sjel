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
