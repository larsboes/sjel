import Foundation

/// The running or next trip of the web app, as the screens show it. The homelab owns it, and Sjel only reads it.
public struct HomelabTrip: Equatable, Sendable {
    /// The ID of the trip in the web app.
    public let id: String
    public let plan: TripPlan
    /// In travel order, also the legs without a time.
    public let legs: [TripLeg]
    /// A change must name it. The web app refuses a change that was made for another revision.
    public let revision: Int
    /// Why the web app takes no change of this trip. Nil when it does.
    public let locked: String?
    /// Nil when the trip has none, or when the owner has hidden it in the web app.
    public let packing: TripPacking?
}

/// The answer of `GET /api/trips/offline`. `web/README.md#offline-copy` owns the format.
public struct TripCopy: HomelabAnswer, Equatable {
    public static let path = "api/trips/offline", fileName = "trip.json"
    /// Older data shows its age.
    public static let oldAfter: TimeInterval = 24 * 3600

    /// When the homelab made the answer.
    public let savedAt: Date
    /// Nil when no trip runs or comes next.
    public let trip: HomelabTrip?

    /// Throws `unreachable` for an answer that is not from the web app, such as the page of a hotel network,
    /// and `unsupported` for a version that this app does not know.
    public static func read(_ data: Data, askedAt: Date? = nil) throws(HomelabFailure) -> TripCopy {
        struct Version: Decodable { let schema: RecordValue }
        guard let version = try? JSONDecoder().decode(Version.self, from: data) else { throw .unreachable }
        guard version.schema == .whole(1), let answer = try? JSONDecoder().decode(Answer.self, from: data), answer.saved_at >= 0 else { throw .unsupported }
        let savedAt = Date(timeIntervalSince1970: Double(answer.saved_at) / 1000)
        guard let view = answer.trip else { return TripCopy(savedAt: savedAt, trip: nil) }
        guard view.plan.format == 1, !view.plan.days.isEmpty, let trip = view.trip() else { throw .unsupported }
        return TripCopy(savedAt: savedAt, trip: trip)
    }
}

/// The fields that the app shows, with the names of the API. More fields in the answer are fine.
private struct Answer: Decodable {
    let saved_at: Int
    let trip: View?

    enum CodingKeys: CodingKey { case saved_at, trip }
    init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        saved_at = try box.decode(Int.self, forKey: .saved_at)
        // A missing trip is an unknown answer. Only `null` means that there is none.
        trip = try box.decodeNil(forKey: .trip) ? nil : box.decode(View.self, forKey: .trip)
    }

    struct View: Decodable {
        let id: String
        let revision: Int
        let locked: String?
        let plan: Plan
        let places: [String: Place]
        let loose: [String]
        let packing: [Packed]?
        let gear: [String: Gear]?
    }
    struct Packed: Decodable {
        let id, name: String
        let item_id: String?
        let count: Int
        let packed: Bool
    }
    struct Gear: Decodable { let name, bag: String }
    struct Custom: Decodable { let hidden: [String]? }
    struct Plan: Decodable {
        let format: Int
        let title, timezone: String
        let start, end, notes: String?
        let days: [Day]
        let custom: Custom?
    }
    struct Day: Decodable {
        let id, date, title, notes: String?
        let items: [Item]
    }
    struct Item: Decodable {
        let id: String
        let kind, title, place_id, location, destination, time, end_time, timezone, end_timezone, notes, booking, alternative_to: String?
        let minutes, end_days: Int?
    }
    struct Place: Decodable {
        let name: String
        let kind: String?
        let lat, lon: Double?
    }
}

private extension String {
    var filled: String? {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

private extension Answer.View {
    /// Nil when the time zone or the dates cannot be read, because then no time would be right.
    func trip() -> HomelabTrip? {
        guard let zone = TimeZone(identifier: plan.timezone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let dated = plan.days.compactMap { day in moment(day.date, "00:00", zone).map { (date: $0, day: day) } }
        guard let start = moment(plan.start, "00:00", zone) ?? dated.first?.date,
              let end = moment(plan.end, "00:00", zone) ?? dated.last?.date, end >= start else { return nil }

        let nights = dated.indices.map { stays(on: $0, in: dated.map(\.day)) }
        var legs: [TripLeg] = []
        var days: [TripPlan.Day] = []
        for (index, (date, day)) in dated.enumerated() {
            let items = day.items.filter { $0.alternative_to == nil }
            let entries = items.filter { $0.kind != "stay" && $0.kind != "note" }
            // A leg without a time comes after what is above it in the plan, or before the first entry with a time.
            var position = entries.lazy.compactMap { time(of: $0, on: day.date, zone).starts }.first ?? date
            var names = Set([nights[index].wakes, nights[index].sleeps].compactMap { $0?.name })
            var stops: [TripPlan.Stop] = []
            for (order, item) in entries.enumerated() {
                let time = time(of: item, on: day.date, zone)
                position = time.starts ?? position
                guard item.kind == "transport" else {
                    stops.append(stop(item, time: time, order: order, names: &names))
                    continue
                }
                let last = index + max(0, item.end_days ?? 0)
                let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) ?? date
                var leg = leg(item, time: time, day: date, zone: zone, position: position, dayEnds: tomorrow,
                              stay: nights.indices.contains(last) ? nights[last].sleeps?.name : nil)
                leg.order = order
                legs.append(leg)
            }
            let notes = items.filter { $0.kind == "note" }.compactMap { [$0.title?.filled, $0.notes?.filled].compactMap { $0 }.joined(separator: ": ").filled }
            days.append(TripPlan.Day(date: date, title: day.title?.filled, stops: stops, wakesAt: nights[index].wakes, sleepsAt: nights[index].sleeps, notes: notes, dayID: day.id))
        }
        // An imported trip keeps its booked legs as tables in the text.
        let text = ([plan.notes] + plan.days.map(\.notes)).compactMap { $0 }
        for var booked in text.flatMap({ BookedLeg.legs(in: $0, tripName: plan.title, relativePath: id) }) where !legs.contains(where: { $0.isSame(booked) }) {
            booked.noteRelativePath = nil
            booked.tripID = id
            let night = days.lastIndex { $0.date <= booked.arrives }
            legs.append(TripLeg(booked, stay: night.flatMap { days[$0].sleepsAt?.name }, isFromHomelab: true))
        }
        legs = legs.inOrder()
        for index in legs.indices where legs[index].time.isUnknown {
            // It is over at the latest when the next leg with a time starts.
            if let next = legs[(index + 1)...].compactMap(\.time.starts).first { legs[index].until = min(legs[index].until, next) }
        }

        let hasStays = plan.days.contains { $0.items.contains { $0.kind == "stay" && $0.alternative_to == nil } }
        let pinned = loose.compactMap { places[$0] }.filter { $0.kind == "station" || ($0.kind == "hotel" && !hasStays) }
            .map { TripPlan.Stop(name: $0.name, summary: nil, kind: $0.kind, latitude: $0.lat, longitude: $0.lon) }
        return HomelabTrip(id: id, plan: TripPlan(title: plan.title, start: start, end: end, days: days, pinned: pinned, relativePath: "",
                                                  markdown: text.joined(separator: "\n\n"), cover: nil, calendar: calendar), legs: legs,
                           revision: revision, locked: locked, packing: list)
    }

    /// A line keeps its saved name when the item record is gone.
    var list: TripPacking? {
        guard let packing, !packing.isEmpty, plan.custom?.hidden?.contains("packing") != true else { return nil }
        return TripPacking(lines: packing.map { line in
            let item = line.item_id.flatMap { gear?[$0] }
            return .init(id: line.id, itemID: line.item_id, name: item?.name.filled ?? line.name.filled ?? "Unnamed item", count: line.count, isPacked: line.packed, bag: item?.bag ?? "")
        })
    }

    /// `HH:MM` on the clock of `zone`, some days after `date`. Nil for anything that is not a date and a time.
    func moment(_ date: String?, plus days: Int = 0, _ time: String?, _ zone: TimeZone) -> Date? {
        guard let date = date?.wholeMatch(of: /(\d{4})-(\d\d)-(\d\d)/), let time = time?.wholeMatch(of: /([01]\d|2[0-3]):([0-5]\d)/),
              let year = Int(date.1), let month = Int(date.2), let day = Int(date.3), let hour = Int(time.1), let minute = Int(time.2),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day + days, hour: hour, minute: minute))
    }

    /// The end is on the clock at the end. A zone that this device does not know leaves its time unknown.
    func time(of item: Answer.Item, on date: String?, _ zone: TimeZone) -> TripTime {
        let startZone = item.timezone.map { TimeZone(identifier: $0) } ?? zone
        let endZone = item.end_timezone.map { TimeZone(identifier: $0) } ?? startZone
        return TripTime(starts: startZone.flatMap { moment(date, item.time, $0) },
                        ends: endZone.flatMap { moment(date, plus: item.end_days ?? 0, item.end_time, $0) }, startZone: startZone, endZone: endZone)
    }

    func place(_ item: Answer.Item) -> Answer.Place? { item.place_id.flatMap { places[$0] } }
    func name(_ item: Answer.Item) -> String { item.title?.filled ?? place(item)?.name ?? item.location?.filled ?? "Unnamed place" }

    /// Two stops of a day need two names, because the routes between them go by name.
    func stop(_ item: Answer.Item, time: TripTime, order: Int, names: inout Set<String>) -> TripPlan.Stop {
        let place = place(item), name = name(item)
        var unique = name, number = 1
        if names.contains(unique), let place, place.name != name { unique = "\(name), \(place.name)" }
        let base = unique
        while !names.insert(unique).inserted {
            number += 1
            unique = "\(base) (\(number))"
        }
        return TripPlan.Stop(name: unique, summary: item.notes?.filled ?? (item.location?.filled == name ? nil : item.location?.filled),
                             kind: place?.kind, latitude: place?.lat, longitude: place?.lon, time: time, order: order, itemID: item.id)
    }

    func leg(_ item: Answer.Item, time: TripTime, day: Date, zone: TimeZone, position: Date, dayEnds: Date, stay: String?) -> TripLeg {
        let place = place(item), title = item.title?.filled ?? "Transport"
        let from = place?.name ?? item.location?.filled, to = item.destination?.filled, mode = LegMode.named(in: title)
        var point: RoutePoint?
        if let place, let lat = place.lat, let lon = place.lon { point = RoutePoint(name: place.name, latitude: lat, longitude: lon) }
        var booked: BookedLeg?
        if let departs = time.starts, let arrives = time.ends, arrives > departs, let from, let to {
            booked = BookedLeg(id: "\(id)/\(item.id)", mode: mode ?? .train, tripName: plan.title, noteRelativePath: nil, tripID: id,
                               code: LegMode.code(in: title) ?? title, origin: from, destination: to, departs: departs, arrives: arrives,
                               bookingRef: item.booking?.filled, coachSeat: item.notes.flatMap(seat), departsZone: time.startZone, arrivesZone: time.endZone)
        }
        return TripLeg(id: "\(id)/\(item.id)", title: title, mode: mode, from: from, to: to, fromPoint: point, time: time, minutes: item.minutes,
                       day: day, dayZone: zone, position: position, until: [time.starts, time.ends].compactMap { $0 }.max() ?? dayEnds,
                       stay: stay, tripTitle: plan.title, isFromHomelab: true, booked: booked)
    }

    /// The seat that the note of an imported ticket starts with.
    func seat(_ notes: String) -> String? { notes.prefixMatch(of: /(?:Coach \w+ )?Seat \w+/).map { String($0.0) } }

    /// The stay of the night before this day and of the coming night, by the rules of `stayOf` in `web/src/lib/trips/insights.ts`.
    func stays(on index: Int, in days: [Answer.Day]) -> (wakes: TripPlan.Stop?, sleeps: TripPlan.Stop?) {
        let all = days[...index].enumerated().flatMap { first, day in
            day.items.filter { $0.kind == "stay" && $0.alternative_to == nil && ($0.end_days ?? 0) > 0 && first + $0.end_days! >= index }
                .map { (item: $0, night: index - first + 1) }
        }
        func stop(_ stay: (item: Answer.Item, night: Int)?) -> TripPlan.Stop? {
            guard let stay else { return nil }
            let place = place(stay.item), nights = stay.item.end_days ?? 0
            let summary = if stay.night > nights { ["Check-out", stay.item.end_time].compactMap { $0 }.joined(separator: " ") }
                else if stay.night == 1, let time = stay.item.time { "Night 1 of \(nights) · check-in \(time)" }
                else { "Night \(stay.night) of \(nights)" }
            return TripPlan.Stop(name: name(stay.item), summary: summary, kind: "hotel", latitude: place?.lat, longitude: place?.lon)
        }
        let coming = all.filter { $0.night <= $0.item.end_days! }
        return (stop(all.first { $0.night > 1 }), stop(coming.last))
    }
}
