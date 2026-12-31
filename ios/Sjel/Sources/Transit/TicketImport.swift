import Foundation
import SjelKit

struct ParsedTicketLeg: Identifiable, Sendable, Equatable {
    var id: String { "\(code)|\(origin)|\(destination)|\(departsISO)" }
    var mode: LegMode = .train
    /// Train or flight number, for example `ICE 123` or `ZZ 101`.
    let code: String
    let origin: String
    let destination: String
    var departsISO: String
    var arrivesISO: String
    var bookingRef: String = ""
    var coachSeat: String = ""
    var fareType: String = ""

    var hasSchedule: Bool {
        guard let dep = TripDate.parse(departsISO), let arr = TripDate.parse(arrivesISO) else { return false }
        return arr > dep
    }

    /// "Fri, Jan 1 · 08:12 – 12:45", on the clocks of the two places.
    var timeText: String? {
        guard let departs = TripDate.parse(departsISO), let zone = TripDate.zone(departsISO) else { return nil }
        let time = TripTime(starts: departs, ends: TripDate.parse(arrivesISO), startZone: zone, endZone: TripDate.zone(arrivesISO))
        return "\(TripTime.style(.dateTime.weekday().month().day(), zone).format(departs)) · \(time.text() ?? "")"
    }

    var ticketLeg: Ticket.Leg {
        Ticket.Leg(mode: mode, code: code, origin: origin, destination: destination, departs: departsISO, arrives: arrivesISO,
                   bookingRef: bookingRef, coachSeat: coachSeat, fareType: fareType)
    }
}

/// Puts the legs of a ticket into a trip of the web app, and its PDF into the vault.
enum TicketImport {
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Travel leaves it out, because the waiting ticket has its own line there.
    static let waits = "Saved on this iPhone. The ticket goes into the trip when the homelab answers."
    static let folder = "\(TripPlan.tripsFolder)/Tickets"

    /// Says what happened. Throws when the ticket is not saved, with the reason.
    @MainActor
    static func save(title: String, choice: Ticket.Choice = .automatic, legs: [ParsedTicketLeg], pdf: (data: Data, name: String?)? = nil,
                     vault: Vault, store: TicketStore?) async throws -> String {
        guard let store else { throw Problem("This build of Sjel has no address of the homelab, so it cannot save tickets.") }
        guard let first = legs.first, legs.allSatisfy(\.hasSchedule) else { throw Problem("Each leg needs a departure and a later arrival.") }
        var path: String?, notes: [String] = []
        if let pdf, !pdf.data.isEmpty {
            // Without its PDF the ticket is still worth saving.
            do { path = try await keep(pdf.data, named: pdf.name, for: first, vault: vault) } catch { notes.append("The PDF was not kept: \(error.localizedDescription)") }
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let ticket = Ticket(title: name.isEmpty ? first.destination : name, choice: choice, pdf: path, legs: legs.map(\.ticketLeg))
        switch try await store.add(ticket) {
        case .saved(_, let trip, _, let otherTimes):
            notes.insert("Saved in \(trip).", at: 0)
            let codes = ticket.legs.filter { otherTimes.contains($0.id) }.map(\.code)
            if !codes.isEmpty { notes.append("The trip has other times for \(codes.formatted(.list(type: .and))). Check them.") }
        case .waiting: notes.insert(waits, at: 0)
        case .refused(let reason):
            try await store.discard(ticket.id)
            throw Problem(reason)
        }
        return notes.joined(separator: " ")
    }

    /// Returns the path in the vault. A different ticket with the same name keeps its own file.
    @MainActor
    static func keep(_ data: Data, named name: String?, for leg: ParsedTicketLeg, vault: Vault) async throws -> String {
        let day = String(leg.departsISO.prefix(10))
        let base = (name?.isEmpty == false ? name! : "ticket.pdf").components(separatedBy: CharacterSet(charactersIn: "/\\:#^[]|?*\"<>")).joined(separator: "_")
        let file = base.hasPrefix(day) ? base : "\(day)-\(leg.code.replacingOccurrences(of: " ", with: ""))-\(base)"
        let files = try vault.files
        // iCloud can hold a file for seconds, so the main actor does not wait for it.
        return try await Task.detached(priority: .userInitiated) {
            let draft = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: draft) }
            try data.write(to: draft, options: .atomic)
            return "\(folder)/\(try files.storeNew(draft, named: file, in: folder, reusingSame: true))"
        }.value
    }
}
