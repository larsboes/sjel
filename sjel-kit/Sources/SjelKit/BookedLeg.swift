import Foundation

/// The kind of leg. Each mode has its own table in a trip note (format: `mac/Sjel/README.md`).
public enum LegMode: String, Codable, Sendable, CaseIterable {
    case train = "Train"
    case flight = "Flight"

    public var header: String { "| \(rawValue) | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |" }
    public var sectionTitle: String { self == .flight ? "## Confirmed Flights" : "## Confirmed Trains" }
    public var systemImage: String { self == .flight ? "airplane" : "tram.fill" }
    /// What the live status calls `platform`.
    public var platformLabel: String { self == .flight ? "Gate" : "Gl." }
}

/// ISO 8601 times as trip tables write them: with or without seconds, with an offset or `Z`.
public enum TripDate {
    private static let formatters: [DateFormatter] = [
        "yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd'T'HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX",
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    public static func parse(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        for formatter in formatters {
            if let date = formatter.date(from: trimmed) { return date }
        }
        return nil
    }

    /// The offset that the text ends with, such as `+01:00` or `Z`.
    public static func zone(_ raw: String) -> TimeZone? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("Z") { return .gmt }
        guard let match = text.firstMatch(of: /T.*([+-])(\d{2}):(\d{2})$/), let hours = Int(match.2), let minutes = Int(match.3) else { return nil }
        return TimeZone(secondsFromGMT: (match.1 == "-" ? -1 : 1) * (hours * 3600 + minutes * 60))
    }

    /// Minutes precision with the offset of `timeZone`, for example `2026-12-05T06:50+01:00`.
    public static func string(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
        return formatter.string(from: date)
    }
}

public struct BookedLeg: Identifiable, Codable, Sendable, Equatable {
    public internal(set) var id: String
    public let mode: LegMode
    public let tripName: String
    /// The old note that it comes from. Nil for a leg from the homelab or from a ticket.
    public internal(set) var noteRelativePath: String?
    /// The trip of the homelab that it belongs to. Nil for a leg from a note or a ticket that waits.
    public internal(set) var tripID: String?
    public let code: String
    public let origin: String
    public let destination: String
    public let departs: Date
    public let arrives: Date
    public let bookingRef: String?
    public internal(set) var coachSeat: String?
    public let fareType: String?
    public internal(set) var ticketPDFRelativePath: String?
    /// The clocks at both ends. Nil means the clock of this device.
    public let departsZone: TimeZone?
    public let arrivesZone: TimeZone?

    public init(
        id: String,
        mode: LegMode,
        tripName: String,
        noteRelativePath: String?,
        tripID: String? = nil,
        code: String,
        origin: String,
        destination: String,
        departs: Date,
        arrives: Date,
        bookingRef: String? = nil,
        coachSeat: String? = nil,
        fareType: String? = nil,
        ticketPDFRelativePath: String? = nil,
        departsZone: TimeZone? = nil,
        arrivesZone: TimeZone? = nil
    ) {
        self.id = id
        self.mode = mode
        self.tripName = tripName
        self.noteRelativePath = noteRelativePath
        self.tripID = tripID
        self.code = code
        self.origin = origin
        self.destination = destination
        self.departs = departs
        self.arrives = arrives
        self.bookingRef = bookingRef
        self.coachSeat = coachSeat
        self.fareType = fareType
        self.ticketPDFRelativePath = ticketPDFRelativePath
        self.departsZone = departsZone
        self.arrivesZone = arrivesZone
    }
}

extension BookedLeg {
    /// Every booked leg in the Train and Flight tables of one trip note. A row needs an arrival after its departure.
    /// With `allowsMissingArrival`, a row without one counts too, and `arrives` equals `departs`.
    public static func legs(in markdown: String, tripName: String, relativePath: String, allowsMissingArrival: Bool = false) -> [BookedLeg] {
        let lines = markdown.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        return LegMode.allCases.flatMap { mode in
            parseTable(mode: mode, lines: lines, tripName: tripName, relativePath: relativePath, allowsMissingArrival: allowsMissingArrival)
        }
    }

    private static func parseTable(mode: LegMode, lines: [String], tripName: String, relativePath: String, allowsMissingArrival: Bool) -> [BookedLeg] {
        guard let headerIdx = lines.firstIndex(of: mode.header), headerIdx + 2 < lines.count else {
            return []
        }

        // Collect optional ticket metadata bullets keyed by train code
        var metaByTrain: [String: (ref: String?, seat: String?, fare: String?, pdf: String?)] = [:]
        for line in lines where line.hasPrefix("- ") {
            let body = String(line.dropFirst(2))
            let parts = body.components(separatedBy: " · ")
            guard let trainKey = parts.first?.trimmingCharacters(in: .whitespaces), !trainKey.isEmpty else { continue }
            var ref: String?
            var seat: String?
            var fare: String?
            var pdf: String?
            for part in parts.dropFirst() {
                if part.hasPrefix("Ref ") {
                    ref = part.replacingOccurrences(of: "Ref ", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "` "))
                } else if part.hasPrefix("Coach ") || part.hasPrefix("Wagen ") {
                    seat = part
                } else if part.hasPrefix("[[") && part.hasSuffix("]]") {
                    pdf = String(part.dropFirst(2).dropLast(2))
                } else {
                    fare = part
                }
            }
            metaByTrain[trainKey] = (ref, seat, fare, pdf)
        }

        var legs: [BookedLeg] = []
        for line in lines.dropFirst(headerIdx + 2).prefix(while: { $0.hasPrefix("|") }) {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
            let cols = trimmed.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cols.count == 6,
                  !cols[0].isEmpty, !cols[1].isEmpty, !cols[2].isEmpty,
                  let dep = TripDate.parse(cols[3]),
                  let arr = TripDate.parse(cols[4]) ?? (allowsMissingArrival ? dep : nil),
                  arr > dep || allowsMissingArrival else { continue }
            let meta = metaByTrain[cols[0]]
            legs.append(
                BookedLeg(
                    id: "\(relativePath)|\(cols[0])|\(cols[3])",
                    mode: mode,
                    tripName: tripName,
                    noteRelativePath: relativePath,
                    code: cols[0],
                    origin: cols[1],
                    destination: cols[2],
                    departs: dep,
                    arrives: arr,
                    bookingRef: meta?.ref,
                    coachSeat: meta?.seat,
                    fareType: meta?.fare,
                    ticketPDFRelativePath: meta?.pdf,
                    departsZone: TripDate.zone(cols[3]),
                    arrivesZone: TripDate.zone(cols[4])
                )
            )
        }
        return legs
    }

    /// Live data helps from half a day before departure until arrival.
    public func wantsLiveStatus(now: Date = .now) -> Bool { departs.timeIntervalSince(now) < 12 * 3600 && arrives.addingTimeInterval(3 * 3600) > now }

    /// The live status, or the schedule when no live source answers. A flight needs its imported boarding pass.
    public func liveStatus() async -> BookedLegLiveStatus {
        switch mode {
        case .train: await RailAPI.track(self)
        case .flight: await BoardingPassStore.liveStatus(for: self) ?? .scheduled(self)
        }
    }
}

/// Live state of a booked train or flight leg. `platform` holds the gate for a flight.
public struct BookedLegLiveStatus: Sendable, Equatable {
    public let code: String
    public let delayMin: Int
    public let cancelled: Bool
    public let platform: String?
    public let platformChanged: Bool
    /// Another train may be allowed (Zugbindung aufgehoben). The railway counts the expected delay at the destination:
    /// 20 minutes, or 60 on international trips. The source gives only the delay at the departure, so this is not certain.
    public let zugbindungLifted: Bool
    /// Arrival including the live delay, when the source reports one.
    public var expectedArrival: Date? = nil
    /// Status text from the source, for example a flight's boarding state.
    public var note: String? = nil
    /// False when no live source answered; the values are then the schedule.
    public var isLive: Bool = true

    /// Honest hint for Zugbindung rules using `ConnectionStatus`.
    /// Says "maybe" while only departure delay is known.
    public var zugbindungHint: String? {
        ConnectionStatus.zugbindungHint(
            expectedDestinationDelayMin: nil,
            departureDelayMin: delayMin,
            cancelled: cancelled
        )
    }

    public init(
        code: String,
        delayMin: Int,
        cancelled: Bool,
        platform: String?,
        platformChanged: Bool,
        zugbindungLifted: Bool,
        expectedArrival: Date? = nil,
        note: String? = nil,
        isLive: Bool = true
    ) {
        self.code = code
        self.delayMin = delayMin
        self.cancelled = cancelled
        self.platform = platform
        self.platformChanged = platformChanged
        self.zugbindungLifted = zugbindungLifted
        self.expectedArrival = expectedArrival
        self.note = note
        self.isLive = isLive
    }

    /// The short form for a Live Activity. Nil while the booked train is the only one.
    public var otherTrainHint: String? {
        guard zugbindungLifted else { return nil }
        return cancelled ? "Cancelled. Look for another train." : "Another train may be allowed. Check it first."
    }

    /// "Cancelled", "+12 min" or "On time".
    public var headline: String { cancelled ? "Cancelled" : delayMin > 0 ? "+\(delayMin) min" : "On time" }

    public static func scheduled(_ leg: BookedLeg) -> BookedLegLiveStatus {
        BookedLegLiveStatus(code: leg.code, delayMin: 0, cancelled: false, platform: nil, platformChanged: false,
                            zugbindungLifted: false, expectedArrival: leg.arrives, isLive: false)
    }

    /// After departure, a lookup without live data keeps the last known status.
    public func keeping(_ last: BookedLegLiveStatus?, of leg: BookedLeg, now: Date = .now) -> BookedLegLiveStatus {
        if !isLive, leg.departs < now, let last, last.code == leg.code { return last }
        return self
    }
}

public extension BookedLeg {
    /// The live arrival of a late leg, else the planned arrival.
    func arrival(live: BookedLegLiveStatus?) -> Date {
        guard let live, live.code == code, !live.cancelled, let expected = live.expectedArrival else { return arrives }
        return max(arrives, expected)
    }
}

public extension [BookedLeg] {
    /// The leg under way, else the next one. A late leg stays until its live arrival.
    func next(live: BookedLegLiveStatus? = nil, now: Date = .now) -> BookedLeg? {
        first { $0.arrival(live: live) > now }
    }

    /// The leg between its planned departure and its arrival. A late leg stays until its live arrival.
    func underWay(live: BookedLegLiveStatus? = nil, now: Date = .now) -> BookedLeg? {
        first { $0.departs <= now && now < $0.arrival(live: live) }
    }

    /// Looks up the next leg.
    func refreshed(_ live: BookedLegLiveStatus?, now: Date = .now) async -> BookedLegLiveStatus? {
        guard let leg = next(live: live, now: now), leg.wantsLiveStatus(now: now) else { return live }
        return await leg.liveStatus().keeping(live, of: leg, now: now)
    }
}
