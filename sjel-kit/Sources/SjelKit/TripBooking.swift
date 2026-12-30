import Foundation

/// A leg or a stay with the names of the web app (`Item` in `web/src/lib/trips/model.ts`). What nobody knows stays out.
public struct BookedItem: Codable, Sendable, Equatable {
    public let id, kind, title, location, destination: String
    public let time, end_time: String?
    /// The nights of a stay, or the days between departure and arrival.
    public let end_days: Int
    public let timezone, end_timezone: String?
    public let booking: String
    public let cost_minor: Int?
    public let currency, state: String
}

/// The mail that a booking came from.
public struct BookingSource: Codable, Sendable, Equatable {
    public let id, title, url, notes: String

    public init(mail link: URL, from sender: String) {
        (id, title, url, notes) = (UUID().uuidString.lowercased(), "Mail from \(sender.prefix(180))", link.absoluteString, "")
    }
}

/// A trip that can take a booking, as `GET /api/trips/bookings` lists it.
public struct BookingTrip: Decodable, Sendable, Equatable, Identifiable {
    struct Booked: Decodable, Equatable { let url, item_id: String }

    public let id, title: String
    /// The first and the last day, such as `2027-02-12`.
    public let start, end: String
    public let timezone, currency: String
    let revision: Int
    let booked: [Booked]

    public func contains(_ day: String) -> Bool { start <= day && day <= end }

    /// "12 – 20 Feb 2027".
    public var dates: String {
        guard let first = PlanDate.day(start), let last = PlanDate.day(end) else { return "" }
        return (first..<last).formatted(.interval.day().month(.abbreviated).year())
    }

    /// The clocks to choose from: the one of the trip and the one of this device. Empty when both show the same time that day.
    public func clocks(on day: String, device: TimeZone = .current) -> [TimeZone] {
        guard let zone = TimeZone(identifier: timezone), let date = PlanDate.day(day), zone.secondsFromGMT(for: date) != device.secondsFromGMT(for: date) else { return [] }
        return [zone, device]
    }
    public static func name(of clock: TimeZone) -> String { TripTime.name(clock, at: .now) }

    /// The trip whose days hold the booking. Of several, one that also holds its end, then the shortest.
    public static func proposed(for draft: BookingDraft, in trips: [BookingTrip]) -> BookingTrip? {
        func length(_ trip: BookingTrip) -> TimeInterval { (PlanDate.day(trip.end) ?? .distantFuture).timeIntervalSince(PlanDate.day(trip.start) ?? .distantPast) }
        let found = trips.filter { $0.contains(draft.day) }
        let whole = found.filter { draft.endDay.isEmpty || $0.contains(draft.endDay) }
        return (whole.isEmpty ? found : whole).min { (length($0), $0.start) < (length($1), $1.start) }
    }
}

/// The form of a booking: what `mail-triage` read, corrected by the owner. An empty text is unknown.
public struct BookingDraft: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Identifiable, Sendable {
        case train, flight, bus, ferry, transfer, hotel

        public var id: Self { self }
        public var title: String { rawValue.capitalized }
        public var isStay: Bool { self == .hotel }
    }

    public var mode: Mode?
    /// Of a train or a flight, such as "ICE 512".
    public var number = ""
    /// The ends of a leg.
    public var from = "", to = ""
    /// Of a hotel.
    public var name = "", address = ""
    /// `2027-02-14` and `09:05`, on the clock of the place.
    public var day = "", time = "", endDay = "", endTime = ""
    /// Time zones. Empty means the clock of the trip.
    public var clock = "", endClock = ""
    public var reference = "", amount = "", currency = ""

    public init() {}

    public var isStay: Bool { mode?.isStay == true }

    /// "Train ICE 512" or the name of the hotel. The trip shows it, and it finds the live data of a train by its number.
    var title: String {
        guard let mode, !mode.isStay else { return Self.clean(name) }
        return [mode.title, Self.clean(number)].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// What is missing before it can go into this trip, or nil. The homelab checks the rest.
    public func problem(in trip: BookingTrip) -> String? {
        guard mode != nil else { return "Choose what it is." }
        guard let first = PlanDate.day(day) else { return "Add the day." }
        guard trip.contains(day) else { return "\(trip.title) has no \(first.formatted(.dateTime.day().month(.wide)))." }
        if isStay {
            if title.isEmpty { return "Add the name of the hotel." }
            guard let nights else { return "Add the day of the check-out." }
            if nights < 1 { return "The check-out is not after the check-in." }
        } else if let nights, nights < 0 { return "The arrival is before the departure." }
        if !Self.clean(amount).isEmpty, minor(in: trip) == nil { return "Write the price as a number, such as 12.50." }
        return nil
    }

    /// The change that adds it, with a name for undo.
    func operation(in trip: BookingTrip, source: BookingSource) -> (summary: String, itemID: String, operation: TripOperation) {
        let clocks = isStay ? [] : trip.clocks(on: day), id = UUID().uuidString.lowercased()
        func filled(_ text: String) -> String? { text.isEmpty ? nil : text }
        func zone(_ chosen: String) -> String? { clocks.isEmpty ? nil : filled(chosen) ?? trip.timezone }
        let item = BookedItem(
            id: id, kind: isStay ? "stay" : "transport", title: title, location: Self.clean(isStay ? address : from), destination: isStay ? "" : Self.clean(to),
            time: filled(time), end_time: filled(endTime), end_days: nights ?? 0, timezone: zone(clock), end_timezone: zone(endClock),
            booking: Self.clean(reference), cost_minor: minor(in: trip), currency: currency(in: trip), state: "confirmed"
        )
        let ends = isStay ? "" : [Self.clean(from), Self.clean(to)].filter { !$0.isEmpty }.joined(separator: " → ")
        return (["Add \(title)", ends].filter { !$0.isEmpty }.joined(separator: ": "), id, .addBooking(date: day, item: item, source: source))
    }

    private var nights: Int? {
        guard let first = PlanDate.day(day), let last = PlanDate.day(endDay) else { return nil }
        return Calendar.current.dateComponents([.day], from: first, to: last).day
    }

    private func currency(in trip: BookingTrip) -> String { currency.isEmpty ? trip.currency : currency }

    /// The price in the smallest unit, by the rules of `parseMoney` in `web/src/lib/trips/money.ts`.
    private func minor(in trip: BookingTrip) -> Int? {
        guard let match = amount.filter({ !$0.isWhitespace }).wholeMatch(of: /(\d{1,10})(?:[.,](\d+))?/) else { return nil }
        let format = NumberFormatter()
        (format.numberStyle, format.currencyCode) = (.currency, currency(in: trip))
        let digits = format.maximumFractionDigits, fraction = String(match.2 ?? "")
        return fraction.count > digits ? nil : Int(match.1 + fraction.padding(toLength: digits, withPad: "0", startingAt: 0))
    }

    /// The web app takes at most 200 characters.
    private static func clean(_ text: String) -> String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }
}

/// A booking that is in a trip.
public struct AddedBooking: Equatable, Sendable {
    public let tripID, tripTitle: String
    /// Its item, for a link to the trip.
    public let itemID: String
    let link: String
}

public enum BookingFailure: LocalizedError, Equatable, Sendable {
    case homelab(HomelabFailure)
    /// Nothing was saved, for this reason.
    case refused(String)
    case unconfirmed
    /// The trip changed after the booking, so an undo would take more away than the booking.
    case cannotUndo

    public var errorDescription: String? {
        switch self {
        case .homelab(let failure): failure.localizedDescription
        case .refused(let reason): reason
        case .unconfirmed: "The homelab did not confirm it. Try again: a booking that arrived is not added twice."
        case .cannotUndo: "The trip changed after that. Remove the booking on the page of the trip."
        }
    }
}

/// Adds the bookings of mails to trips and takes them back. `TripEditor` sends them, so each one has a revision and an undo.
public struct BookingDesk: Sendable {
    private let server: URL
    private let editor: TripEditor
    private let transport: RecordStore.Send

    public init(server: URL, editor: TripEditor, send: RecordStore.Send? = nil) {
        (self.server, self.editor, transport) = (server, editor, send ?? HomelabSession.send(timeout: 10))
    }

    /// By their first day.
    public func trips() async throws(BookingFailure) -> [BookingTrip] {
        struct Answer: Decodable { let trips: [BookingTrip] }
        guard let (data, response) = try? await transport(URLRequest(url: server.appending(path: "api/trips/bookings"))),
              let status = (response as? HTTPURLResponse)?.statusCode else { throw .homelab(.unreachable) }
        // A web app from before takes no bookings.
        if status == 404 { return [] }
        if status == 403 { throw .homelab(.noAccess) }
        guard status == 200, let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw .homelab(.unreachable) }
        return answer.trips.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    /// The trip that has a booking of this mail.
    public static func added(_ link: URL, in trips: [BookingTrip]) -> AddedBooking? {
        for trip in trips {
            if let booked = trip.booked.first(where: { $0.url == link.absoluteString }) {
                return AddedBooking(tripID: trip.id, tripTitle: trip.title, itemID: booked.item_id, link: booked.url)
            }
        }
        return nil
    }

    /// Reads the trips first, so the change starts from the present revision, and a booking whose answer got lost is found.
    public func add(_ draft: BookingDraft, mail link: URL, from sender: String, to tripID: String) async throws(BookingFailure) -> AddedBooking {
        let trips = try await trips()
        if let known = Self.added(link, in: trips) {
            _ = try? await editor.settle(known.tripID)
            return known
        }
        guard let trip = trips.first(where: { $0.id == tripID }) else { throw .refused("This trip takes no booking any more.") }
        if let problem = draft.problem(in: trip) { throw .refused(problem) }
        await forget(link, in: tripID)
        let change = draft.operation(in: trip, source: BookingSource(mail: link, from: sender))
        switch await editor.change(trip.id, base: trip.revision, summary: change.summary, [change.operation]) {
        case .saved: return AddedBooking(tripID: trip.id, tripTitle: trip.title, itemID: change.itemID, link: link.absoluteString)
        case .conflict:
            await forget(link, in: tripID)
            throw .refused("The trip changed on another device a moment ago. Nothing was saved. Try again.")
        case .refused(let reason): throw .refused(reason)
        case .unconfirmed: throw .unconfirmed
        case .noAccess: throw .homelab(.noAccess)
        }
    }

    /// Only while nothing else changed the trip since.
    public func undo(_ added: AddedBooking) async throws(BookingFailure) {
        guard let trip = try await trips().first(where: { $0.id == added.tripID }),
              let last = try? await editor.undoable(trip.id, revision: trip.revision), last.adds(added.link) else { throw .cannotUndo }
        switch await editor.undo(trip.id, revision: trip.revision) {
        case .saved: return
        case .noAccess: throw .homelab(.noAccess)
        case .unconfirmed: throw .unconfirmed
        case .conflict, .refused: throw .cannotUndo
        }
    }

    /// A try that did not arrive must not wait on the page of the trip, because the mail still has its form.
    private func forget(_ link: URL, in tripID: String) async {
        _ = try? await editor.settle(tripID)
        for edit in (try? await editor.open(tripID)) ?? [] where edit.adds(link.absoluteString) { try? await editor.discard(edit.id) }
    }
}

private extension TripEdit {
    func adds(_ link: String) -> Bool {
        guard case .change(let operations) = work else { return false }
        return operations.contains { if case .addBooking(_, _, let source) = $0 { source.url == link } else { false } }
    }
}

#if DEBUG
import Synchronization

/// A stand-in for the web app with invented trips, by the rules of `web/src/lib/server/trips/service.ts`.
public final class SampleBookingServer: Sendable {
    public struct Trip: Sendable {
        let id, title, start, end, timezone: String
        /// The bookings after each revision, the first one before any change.
        var revisions: [[(url: String, item: Data)]] = [[]]
        var changes: [String?] = [nil]

        public init(_ id: String, _ title: String, _ start: String, _ end: String, timezone: String = "Europe/Berlin") {
            (self.id, self.title, self.start, self.end, self.timezone) = (id, title, start, end, timezone)
        }
    }
    public enum Line: Sendable { case fine, down, losesAnswer }
    private let state: Mutex<(line: Line, trips: [Trip], bodies: [Data])>

    public init(_ trips: [Trip]) { state = Mutex((.fine, trips, [])) }

    public static func trips() -> [Trip] {
        [Trip("coast", "Salt Coast", "2027-02-12", "2027-02-20", timezone: "Europe/Lisbon"), Trip("lakes", "Three Lakes", "2027-05-01", "2027-05-09"),
         Trip("winter", "Winter in the north", "2027-02-01", "2027-03-15")]
    }

    public func set(_ line: Line) { state.withLock { $0.line = line } }
    /// A change of another device.
    public func touch(_ id: String) { state.withLock { state in Self.write(&state.trips, id) { ($0.revisions.last!, nil) } } }
    /// The bodies of all writes, as the web app got them.
    public var bodies: [[String: Any]] { state.withLock { $0.bodies }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    /// The items in a trip now.
    public func items(_ id: String) -> [[String: Any]] {
        state.withLock { $0.trips.first { $0.id == id }?.revisions.last ?? [] }.compactMap { try? JSONSerialization.jsonObject(with: $0.item) as? [String: Any] }
    }

    private static func write(_ trips: inout [Trip], _ id: String, _ change: (Trip) -> ([(url: String, item: Data)], String?)) {
        guard let index = trips.firstIndex(where: { $0.id == id }) else { return }
        let (items, name) = change(trips[index])
        trips[index].revisions.append(items)
        trips[index].changes.append(name)
    }

    @Sendable public func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try state.withLock { state in
            func answer(_ status: Int, _ value: Any) throws -> (Data, URLResponse) {
                (try JSONSerialization.data(withJSONObject: value), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
            if case .down = state.line { throw URLError(.notConnectedToInternet) }
            let path = request.url!.pathComponents, last = path.last!
            if last == "bookings" {
                return try answer(200, ["trips": state.trips.map { trip in
                    ["id": trip.id, "title": trip.title, "start": trip.start, "end": trip.end, "timezone": trip.timezone, "currency": "EUR", "revision": trip.revisions.count,
                     "booked": trip.revisions.last!.map { ["url": $0.url, "item_id": (try? JSONSerialization.jsonObject(with: $0.item) as? [String: Any])?["id"] ?? ""] }] as [String: Any]
                }])
            }
            guard let trip = state.trips.first(where: { path.contains($0.id) }) else { return try answer(404, ["error": "There is no such trip."]) }
            if last == "revisions" {
                return try answer(200, trip.changes.enumerated().reversed().map { ["revision": $0 + 1, "summary": "Change", "saved_at": "2026-12-29T09:00:00.000Z", "change_id": $1 ?? NSNull()] as [String: Any] })
            }
            let data = request.httpBody ?? Data(), body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            state.bodies.append(data)
            guard body["base_revision"] as? Int == trip.revisions.count else { return try answer(409, ["error": "This trip was changed somewhere else in the meantime. Nothing was saved."]) }
            var items = trip.revisions.last!
            if last == "restore" { items = trip.revisions[(body["revision"] as! Int) - 1] }
            else if let operation = (body["operations"] as? [[String: Any]])?.first, let item = operation["item"], let url = (operation["source"] as? [String: Any])?["url"] as? String {
                if state.trips.contains(where: { $0.revisions.last!.contains { $0.url == url } }) { return try answer(422, ["error": "This booking is already in the trip."]) }
                items.append((url, try JSONSerialization.data(withJSONObject: item)))
            }
            Self.write(&state.trips, trip.id) { _ in (items, body["change_id"] as? String) }
            if case .losesAnswer = state.line {
                state.line = .fine
                throw URLError(.networkConnectionLost)
            }
            return try answer(200, ["revision": trip.revisions.count + 1])
        }
    }

    public func desk(folder: URL = .temporaryDirectory.appending(path: "bookings-\(UUID().uuidString)")) -> BookingDesk {
        let server = URL(string: "https://sjel.example")!
        return BookingDesk(server: server, editor: TripEditor(server: server, folder: folder, send: send), send: send)
    }
}
#endif
