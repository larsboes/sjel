import Foundation

/// A ticket that this device read, for `POST /api/trips/tickets` of the web app.
public struct Ticket: Codable, Sendable, Equatable, Identifiable {
    public struct Leg: Codable, Sendable, Equatable, Identifiable {
        /// Becomes the ID of the item in the trip.
        public let id: String
        public let mode: LegMode
        /// Train or flight number, for example `ICE 123` or `ZZ 101`.
        public let code, origin, destination: String
        /// ISO 8601 with the distance to UTC, on the clock at that place.
        public let departs, arrives: String
        public let bookingRef, coachSeat, fareType: String

        public init(mode: LegMode, code: String, origin: String, destination: String, departs: String, arrives: String,
                    bookingRef: String = "", coachSeat: String = "", fareType: String = "") {
            id = UUID().uuidString.lowercased()
            (self.mode, self.code, self.origin, self.destination) = (mode, code, origin, destination)
            (self.departs, self.arrives, self.bookingRef, self.coachSeat, self.fareType) = (departs, arrives, bookingRef, coachSeat, fareType)
        }
    }

    /// Which trip gets it.
    public enum Choice: Codable, Sendable, Hashable {
        /// The trip that has these days, otherwise a new one. The web app decides, so this works without a connection.
        case automatic
        case new
        case trip(String)

        var text: String {
            switch self {
            case .automatic: "auto"
            case .new: "new"
            case .trip(let id): id
            }
        }
    }

    public enum State: Codable, Sendable, Equatable {
        /// Only on this device until the homelab answers.
        case waiting
        /// The homelab does not take it, for this reason.
        case refused(String)
        /// In this trip. `items` has the item of each leg, and `otherTimes` the legs that the trip has at other times.
        case saved(tripID: String, title: String, items: [String: String], otherTimes: [String])
    }

    public let id: String
    /// Names a new trip.
    public let title: String
    public internal(set) var choice: Choice
    /// Where the PDF is in the vault.
    public let pdf: String?
    public let legs: [Leg]
    public internal(set) var state = State.waiting

    public init(title: String, choice: Choice = .automatic, pdf: String? = nil, legs: [Leg]) {
        (id, self.title, self.choice, self.pdf, self.legs) = (UUID().uuidString.lowercased(), title, choice, pdf, legs)
    }

    var isSaved: Bool { if case .saved = state { true } else { false } }
    var ends: Date { legs.compactMap { TripDate.parse($0.arrives) }.max() ?? .distantPast }

    /// "ICE 100 · Alpha → Beta".
    public var summary: String { legs.first.map { "\($0.code) · \($0.origin) → \($0.destination)" } ?? title }

    /// The legs as the screens and the tracking use them.
    var booked: [BookedLeg] {
        legs.compactMap { leg in
            guard let departs = TripDate.parse(leg.departs), let arrives = TripDate.parse(leg.arrives), arrives > departs else { return nil }
            func filled(_ text: String) -> String? { text.isEmpty ? nil : text }
            return BookedLeg(id: Self.legPrefix + leg.id, mode: leg.mode, tripName: title, noteRelativePath: nil, code: leg.code, origin: leg.origin, destination: leg.destination,
                             departs: departs, arrives: arrives, bookingRef: filled(leg.bookingRef), coachSeat: filled(leg.coachSeat), fareType: filled(leg.fareType),
                             ticketPDFRelativePath: pdf, departsZone: TripDate.zone(leg.departs), arrivesZone: TripDate.zone(leg.arrives))
        }
    }
    static let legPrefix = "ticket/"
}

/// Keeps the tickets of this device until they are in a trip of the web app.
///
/// Each ticket is in the file before it goes out. The web app takes each one once, so a ticket whose answer got lost goes out again.
/// A saved ticket stays until its journey is over, for its PDF and its seat.
public actor TicketStore {
    private struct Contents: Codable {
        var format = 1
        var tickets: [Ticket] = []
    }
    public struct Unreadable: LocalizedError {
        public var errorDescription: String? { "The ticket was not saved, because Sjel cannot read the earlier tickets on this device." }
    }
    /// How long a saved ticket stays after its last arrival.
    static let keptAfterArrival: TimeInterval = 24 * 3600

    private let server: URL
    private let file: URL
    private let transport: RecordStore.Send
    private var isSending = false

    /// - Parameter folder: must be private to the app, because a ticket has a booking code.
    public init(server: URL, folder: URL, send: RecordStore.Send? = nil) {
        self.server = server
        file = folder.appending(path: "tickets.json")
        transport = send ?? HomelabSession.send(timeout: 10)
    }

    public func all() throws -> [Ticket] { try read().tickets }

    /// Keeps the ticket, then sends it. Throws only when it could not be kept.
    public func add(_ ticket: Ticket) async throws -> Ticket.State {
        try change { $0.append(ticket) }
        await send()
        return (try? all().first { $0.id == ticket.id })?.state ?? .waiting
    }

    /// Sends what waits, the oldest first. It stops when the homelab does not answer.
    public func send(now: Date = .now) async {
        guard !isSending, let tickets = try? all() else { return }
        isSending = true
        defer { isSending = false }
        for ticket in tickets where ticket.state == .waiting {
            guard let state = await post(ticket) else { break }
            try? change { tickets in
                for index in tickets.indices where tickets[index].id == ticket.id { tickets[index].state = state }
            }
        }
        if tickets.contains(where: { $0.isSaved && Self.isOver($0, now) }) { try? change { $0.removeAll { $0.isSaved && Self.isOver($0, now) } } }
    }

    /// A refused ticket goes out again, into the trip that the homelab chooses.
    public func retry(_ id: String) async throws {
        try change { tickets in
            for index in tickets.indices where tickets[index].id == id && !tickets[index].isSaved { (tickets[index].choice, tickets[index].state) = (.automatic, .waiting) }
        }
        await send()
    }

    /// Forgets a ticket that is in no trip.
    public func discard(_ id: String) throws { try change { $0.removeAll { $0.id == id && !$0.isSaved } } }

    /// The trips that can take a ticket, by their first day. Nil when the homelab does not answer.
    public func trips() async -> [BookingTrip]? {
        struct Answer: Decodable { let trips: [BookingTrip] }
        guard let (data, response) = try? await transport(URLRequest(url: server.appending(path: "api/trips/bookings"))), (response as? HTTPURLResponse)?.statusCode == 200,
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return nil }
        return answer.trips.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    private static func isOver(_ ticket: Ticket, _ now: Date) -> Bool { ticket.ends.addingTimeInterval(keptAfterArrival) < now }

    /// Nil when nobody knows whether it arrived, or when this web app is from before.
    private func post(_ ticket: Ticket) async -> Ticket.State? {
        struct Leg: Encodable { let id, title, from, to, departs, arrives, booking, notes: String }
        struct Body: Encodable { let id, trip, title, timezone, currency, file: String, legs: [Leg] }
        struct Saved: Decodable {
            struct Leg: Decodable { let id: String, item_id: String?, other_times: Bool }
            let trip_id, title: String, legs: [Leg]
        }
        struct Refusal: Decodable { let error: String }
        func short(_ text: String, _ length: Int = 200) -> String { String(text.prefix(length)) }
        let legs = ticket.legs.map { leg in
            Leg(id: leg.id, title: short("\(leg.mode == .flight ? "Flight" : "Train") \(leg.code)"), from: short(leg.origin), to: short(leg.destination), departs: leg.departs, arrives: leg.arrives,
                booking: short(leg.bookingRef), notes: short([leg.coachSeat, leg.fareType].filter { !$0.isEmpty }.joined(separator: " · ")))
        }
        let body = Body(id: ticket.id, trip: ticket.choice.text, title: short(ticket.title), timezone: TimeZone.current.identifier,
                        currency: Locale.current.currency?.identifier ?? "EUR", file: short(ticket.pdf ?? "", 500), legs: legs)
        var request = URLRequest(url: server.appending(path: "api/trips/tickets"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Sjel")
        request.httpBody = try? JSONEncoder().encode(body)
        guard let (data, response) = try? await transport(request), let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
        if status == 409 || status == 422 { return .refused((try? JSONDecoder().decode(Refusal.self, from: data))?.error ?? "The homelab did not take this ticket.") }
        guard status == 200, let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return nil }
        let items = saved.legs.compactMap { leg in leg.item_id.map { (leg.id, $0) } }
        return .saved(tripID: saved.trip_id, title: saved.title, items: Dictionary(items) { first, _ in first }, otherTimes: saved.legs.filter(\.other_times).map(\.id))
    }

    /// An unreadable file throws and stays as it is, because only this device has the waiting tickets.
    private func read() throws -> Contents {
        guard FileManager.default.fileExists(atPath: file.path) else { return Contents() }
        guard let contents = try? JSONDecoder().decode(Contents.self, from: Data(contentsOf: file)), contents.format == 1 else { throw Unreadable() }
        return contents
    }

    private func change(_ edit: (inout [Ticket]) -> Void) throws {
        var contents = try read()
        edit(&contents.tickets)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(contents).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

public extension [Ticket] {
    /// The trip and the item of a leg from the homelab or from a ticket that is saved by now. Nil while its ticket still waits.
    func item(of legID: String, tripID: String?) -> (tripID: String, itemID: String)? {
        if let tripID { return (tripID, legID.hasPrefix("\(tripID)/") ? String(legID.dropFirst(tripID.count + 1)) : legID) }
        guard legID.hasPrefix(Ticket.legPrefix) else { return nil }
        let id = String(legID.dropFirst(Ticket.legPrefix.count))
        for ticket in self {
            if case .saved(let trip, _, let items, _) = ticket.state, let item = items[id] { return (trip, item) }
        }
        return nil
    }
}

/// Which trips a ticket with these days can go into.
public enum TicketDays {
    /// Days between a trip and a ticket that can still belong together.
    static let reach = 14

    /// The one that the web app chooses: the shortest that has all days.
    public static func fitting(_ first: String, _ last: String, in trips: [BookingTrip]) -> BookingTrip? {
        func length(_ trip: BookingTrip) -> Int { distance(trip.start, trip.end) ?? .max }
        return trips.filter { $0.contains(first) && $0.contains(last) }.min { (length($0), $0.start) < (length($1), $1.start) }
    }

    public static func nearby(_ first: String, _ last: String, in trips: [BookingTrip]) -> [BookingTrip] {
        trips.filter { (distance(last, $0.start) ?? .max) <= reach && (distance($0.end, first) ?? .max) <= reach }
    }

    private static func distance(_ from: String, _ to: String) -> Int? {
        guard let from = PlanDate.day(from), let to = PlanDate.day(to) else { return nil }
        return Calendar.current.dateComponents([.day], from: from, to: to).day
    }
}
