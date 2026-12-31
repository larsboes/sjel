import Foundation

/// When something starts and ends, on the clocks at both ends. What the plan does not know stays nil.
public struct TripTime: Equatable, Sendable, Codable {
    public let starts: Date?
    public let ends: Date?
    /// Nil means the clock of this device.
    public let startZone: TimeZone?
    public let endZone: TimeZone?

    public init(starts: Date? = nil, ends: Date? = nil, startZone: TimeZone? = nil, endZone: TimeZone? = nil) {
        self.starts = starts
        self.ends = ends
        self.startZone = startZone
        self.endZone = endZone
    }

    public var isUnknown: Bool { starts == nil && ends == nil }

    /// "09:40", or "09:40 Lisbon" when that clock differs from the one of this device or at the other end.
    public func startText(device: TimeZone = .current) -> String? {
        starts.map { Self.clock($0, startZone, device: device, named: hasTwoClocks(device)) }
    }

    /// Like `startText`. An end on another day has its weekday.
    public func endText(device: TimeZone = .current) -> String? {
        guard let ends else { return nil }
        let text = Self.clock(ends, endZone, device: device, named: hasTwoClocks(device))
        guard let starts, Self.day(starts, startZone ?? device) != Self.day(ends, endZone ?? device) else { return text }
        return "\(Self.style(.dateTime.weekday(.abbreviated), endZone ?? device).format(ends)) \(text)"
    }

    /// "09:40 – 12:10", "10:35 Berlin – 12:50 Lisbon" or "09:40". Nil when no time is known.
    public func text(device: TimeZone = .current) -> String? {
        switch (startText(device: device), endText(device: device)) {
        case (let start?, let end?):
            // One name is enough for one clock.
            hasTwoClocks(device) ? "\(start) – \(end)" : "\(Self.clock(starts!, nil, device: startZone ?? device, named: false)) – \(end)"
        case (let start?, nil): start
        case (nil, let end?): "until \(end)"
        case (nil, nil): nil
        }
    }

    private func hasTwoClocks(_ device: TimeZone) -> Bool {
        guard let starts, let ends else { return false }
        return (startZone ?? device).secondsFromGMT(for: starts) != (endZone ?? device).secondsFromGMT(for: starts)
            || (startZone ?? device).secondsFromGMT(for: ends) != (endZone ?? device).secondsFromGMT(for: ends)
    }

    private static func clock(_ date: Date, _ zone: TimeZone?, device: TimeZone, named: Bool) -> String {
        let place = zone ?? device
        let text = style(.dateTime.hour().minute(), place).format(date)
        let differs = place.secondsFromGMT(for: date) != device.secondsFromGMT(for: date)
        return named || differs ? "\(text) \(name(place, at: date))" : text
    }

    /// `Europe/Lisbon` becomes "Lisbon". A zone that is only an offset becomes "GMT+1".
    static func name(_ zone: TimeZone, at date: Date) -> String {
        guard zone.identifier.contains("/"), !zone.identifier.hasPrefix("Etc/"), let city = zone.identifier.split(separator: "/").last else {
            return zone.abbreviation(for: date) ?? zone.identifier
        }
        return city.replacingOccurrences(of: "_", with: " ")
    }

    public static func style(_ style: Date.FormatStyle, _ zone: TimeZone) -> Date.FormatStyle {
        var style = style
        style.timeZone = zone
        return style
    }

    private static func day(_ date: Date, _ zone: TimeZone) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.dateComponents([.year, .month, .day], from: date)
    }
}

/// A journey as its plan has it. `booked` is there when both times and both ends are known, and only then Sjel can track it.
public struct TripLeg: Identifiable, Equatable, Sendable {
    public let id: String
    /// "Flight ZZ 101", as the plan names it.
    public let title: String
    /// The train or flight number in the title, else the title.
    public let code: String
    /// Nil when the plan does not say, for example for a ferry.
    public let mode: LegMode?
    public let from: String?
    public let to: String?
    /// Where it starts, when the plan has the place.
    public let fromPoint: RoutePoint?
    public let time: TripTime
    /// How long it takes. A plan can know this without a time.
    public let minutes: Int?
    /// Midnight of its day in the plan, and the zone of that midnight.
    public let day: Date
    public let dayZone: TimeZone
    /// Orders the legs. Never shown, because a leg without a time has one too.
    let position: Date
    /// The place among the stops and legs of its day, as the plan lists them. Nil for a leg from a table or a ticket.
    var order: Int?
    /// When it is no longer the next leg. The end of its day when no time is known.
    public internal(set) var until: Date
    /// Where the traveller sleeps after it.
    public let stay: String?
    public let tripTitle: String
    /// From the homelab, not from a ticket.
    public let isFromHomelab: Bool
    public internal(set) var booked: BookedLeg?

    public var systemImage: String { mode?.systemImage ?? "arrow.triangle.swap" }
    /// "Alpha → Beta", or the end that is known.
    public var route: String? {
        let ends = [from, to].compactMap { $0 }
        return ends.isEmpty ? nil : ends.joined(separator: " → ")
    }
    /// "Leaves in 40 min", "Arrives 12:10", or that the plan has no time.
    public func headline(live: BookedLegLiveStatus? = nil, now: Date = .now) -> String {
        guard let departs = time.starts else { return "\(dayText), no time in the plan" }
        if departs <= now {
            let arrival = live.flatMap { $0.isLive && $0.code == code ? $0.expectedArrival : nil }.map { TripTime(ends: $0, endZone: time.endZone) } ?? time
            return arrival.endText().map { "Arrives \($0)" } ?? "Under way"
        }
        let minutes = Int((departs.timeIntervalSince(now) / 60).rounded(.up))
        if minutes < 120 { return "Leaves in \(minutes) min" }
        return "Leaves \(departs.formatted(.relative(presentation: .named)))"
    }
    /// Its times, or how long it takes.
    public var timeText: String {
        let length = minutes.map { Duration.seconds($0 * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)) }
        return [time.text() ?? "No time in the plan", time.ends == nil ? length : nil].compactMap { $0 }.joined(separator: " · ")
    }
    public var dayText: String { TripTime.style(.dateTime.weekday(.abbreviated).day().month(.abbreviated), dayZone).format(day) }

    init(id: String, title: String, mode: LegMode?, from: String?, to: String?, fromPoint: RoutePoint?, time: TripTime, minutes: Int?,
         day: Date, dayZone: TimeZone, position: Date, until: Date, stay: String?, tripTitle: String, isFromHomelab: Bool, booked: BookedLeg?) {
        self.id = id
        self.title = title
        code = LegMode.code(in: title) ?? title
        self.mode = mode
        self.from = from
        self.to = to
        self.fromPoint = fromPoint
        self.time = time
        self.minutes = minutes
        self.day = day
        self.dayZone = dayZone
        self.position = position
        self.until = until
        self.stay = stay
        self.tripTitle = tripTitle
        self.isFromHomelab = isFromHomelab
        self.booked = booked
    }

    /// A leg from a table in a note or in the text of a homelab trip.
    public init(_ leg: BookedLeg, stay: String? = nil, isFromHomelab: Bool = false) {
        let zone = leg.departsZone ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        self.init(id: leg.id, title: leg.code, mode: leg.mode, from: leg.origin, to: leg.destination, fromPoint: nil,
                  // A row without an arrival has the departure there.
                  time: TripTime(starts: leg.departs, ends: leg.arrives > leg.departs ? leg.arrives : nil, startZone: leg.departsZone, endZone: leg.arrivesZone), minutes: nil,
                  day: calendar.startOfDay(for: leg.departs), dayZone: zone, position: leg.departs, until: leg.arrives, stay: stay,
                  tripTitle: leg.tripName, isFromHomelab: isFromHomelab, booked: leg)
    }

    /// The same journey: the same number on the same day, or the same minute of departure.
    func isSame(_ other: BookedLeg) -> Bool {
        if let starts = time.starts, starts == other.departs { return true }
        let distance = time.starts.map { abs($0.timeIntervalSince(other.departs)) <= 12 * 3600 }
            ?? (day <= other.departs && other.departs < day.addingTimeInterval(24 * 3600))
        return distance && LegMode.plain(code) == LegMode.plain(other.code)
    }

    /// The legs of the homelab trip, each with the PDF and the seat of its ticket in the vault.
    /// When the homelab has no time for a leg, an imported ticket replaces it. `oldNote`, from which the trip was imported, must not:
    /// the homelab owns the plan.
    public static func withTickets(_ homelab: [TripLeg], _ tickets: [BookedLeg], oldNote: String?) -> [TripLeg] {
        homelab.map { leg in
            guard let ticket = tickets.first(where: leg.isSame) else { return leg }
            if leg.time.isUnknown, ticket.noteRelativePath != oldNote {
                var known = TripLeg(ticket, stay: leg.stay)
                known.order = leg.order
                return known
            }
            guard var booked = leg.booked else { return leg }
            booked.ticketPDFRelativePath = booked.ticketPDFRelativePath ?? ticket.ticketPDFRelativePath
            booked.coachSeat = booked.coachSeat ?? ticket.coachSeat
            var leg = leg
            leg.booked = booked
            return leg
        }.inOrder()
    }

    /// Those legs together with every other ticket. No journey is there twice, and `oldNote` adds none.
    /// - Parameter saved: tickets that are in a trip of the homelab. They only add the PDF and the seat to its legs.
    public static func merged(_ homelab: [TripLeg], tickets: [BookedLeg], saved: [BookedLeg] = [], oldNote: String?) -> [TripLeg] {
        let others = tickets.filter { ticket in
            (oldNote == nil || ticket.noteRelativePath != oldNote) && !homelab.contains { $0.isSame(ticket) }
        }
        return (withTickets(homelab, saved + tickets, oldNote: oldNote) + others.map { TripLeg($0) }).inOrder()
    }
}

public extension [TripLeg] {
    /// The leg under way, else the next one. A late leg stays until its live arrival.
    func next(live: BookedLegLiveStatus? = nil, now: Date = .now) -> TripLeg? { first { $0.until(live: live) > now } }

    /// The legs that still have to leave. A leg without a time counts until its day ends.
    func ahead(now: Date = .now) -> [TripLeg] { filter { ($0.time.starts ?? $0.until) > now } }

    /// The next leg that leaves at a known time, for what needs a time, such as Today.
    func nextDeparture(now: Date = .now) -> TripLeg? { ahead(now: now).first { $0.time.starts != nil } }

    internal func inOrder() -> [TripLeg] {
        enumerated().sorted { ($0.element.position, $0.offset) < ($1.element.position, $1.offset) }.map(\.element)
    }
}

extension TripLeg {
    func until(live: BookedLegLiveStatus?) -> Date { booked?.arrival(live: live) ?? until }
}

extension LegMode {
    private static let trains: Set = ["ICE", "IC", "EC", "ECE", "RE", "RB", "RS", "S", "IRE", "MEX", "TGV", "RJ", "RJX", "NJ", "EN", "ES", "EST", "FLX", "TER", "IR"]

    /// The number in a title, such as "ZZ 101" in "Flight ZZ 101".
    static func code(in title: String) -> String? {
        title.firstMatch(of: /\b([A-Z]{1,4}|[A-Z][0-9]|[0-9][A-Z]) ?\d{1,5}\b/).map { String($0.0) }
    }

    static func plain(_ code: String) -> String { code.uppercased().filter { !$0.isWhitespace } }

    /// What the title says. Nil when it does not say it, because a wrong symbol is worse than a neutral one.
    static func named(in title: String) -> LegMode? {
        let words = Set(title.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["flight", "flug", "plane"]) { return .flight }
        if !words.isDisjoint(with: ["train", "zug", "bahn", "railway", "sleeper", "eurostar"]) { return .train }
        guard let code = code(in: title) else { return nil }
        return trains.contains(String(code.prefix { $0.isLetter })) ? .train : nil
    }
}
