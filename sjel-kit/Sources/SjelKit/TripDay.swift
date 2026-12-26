import Foundation

/// One line of a day: a leg, a stop, the stay at an end of the day, or the station where the way on foot starts or ends.
public struct DayRow: Identifiable, Sendable {
    public enum Content: Equatable, Sendable {
        case leg(TripLeg)
        /// The number is the same in the list and on the map.
        case stop(TripPlan.Stop, number: Int)
        case stay(TripPlan.Stop)
        case station(RoutePoint)
    }

    public let id: Int
    public let content: Content
    /// The way from the place before it. A leg in between leaves none.
    public let route: TripRoute?
    /// Where the way starts, when that is not the row above.
    public let routeStart: String?
}

/// A day in the order in which it happens.
///
/// Stops and legs with a time go in time order. An entry without one stays behind the entry that the plan has before it, or before the first
/// entry with a time when nothing with a time is before it. The stay where the day starts is first, and the stay of the coming night is last.
struct DayOutline {
    enum Entry: Equatable {
        case leg(TripLeg), stop(TripPlan.Stop), station(RoutePoint)
        /// `isOnlyStart`: the same stay is there again at the end, with its details. This one shows only with a way from it.
        case stay(TripPlan.Stop, isOnlyStart: Bool)

        var isLeg: Bool { if case .leg = self { true } else { false } }
        var stop: TripPlan.Stop? { if case .stop(let stop) = self { stop } else { nil } }
        var point: RoutePoint? {
            switch self {
            case .leg: nil
            case .stop(let stop), .stay(let stop, _): stop.point
            case .station(let point): point
            }
        }
    }

    private(set) var entries: [Entry] = []
    /// The legs whose stations are an end of the way on foot: where the trip arrives on its first day and leaves on its last.
    private(set) var arrival: TripLeg?
    private(set) var departure: TripLeg?
    /// Index in `entries` where each station goes.
    private var arrivalIndex = 0, departureIndex = 0
    /// False when nothing says where the legs belong between the stops. Then they head the day and do not cut its way.
    private var knowsLegs = true

    init(plan: TripPlan, day: TripPlan.Day, legs: [TripLeg]) {
        let isFirst = day.date == plan.days.first?.date, isLast = day.date == plan.days.last?.date
        let ordered = Self.inOrder(day.stops, legs)
        knowsLegs = ordered != nil
        let middle = ordered ?? day.stops.map { .stop($0) }

        // Without stays in the plan, its hotels belong to every day. The first one stands for the night.
        let hotels = plan.pinned.filter { $0.kind == "hotel" }
        let wakes = day.wakesAt ?? (isFirst && !isLast ? nil : hotels.first), sleeps = day.sleepsAt ?? (isLast ? nil : hotels.first)
        let head: [Entry] = hotels.dropFirst().map { .stay($0, isOnlyStart: false) } + [wakes].compactMap { $0 }.map { .stay($0, isOnlyStart: $0.name == sleeps?.name) }
        let tail: [Entry] = [sleeps].compactMap { $0 }.map { .stay($0, isOnlyStart: false) }
        let unplaced: [Entry] = knowsLegs ? [] : legs.map { .leg($0) }
        entries = unplaced + head + middle + tail

        // A station only helps when a place is on its side of the leg.
        if isFirst {
            if knowsLegs {
                if let index = entries.indices.first(where: { $0 > 0 && !entries[$0].isLeg && entries[$0 - 1].isLeg }), case .leg(let leg) = entries[index - 1] {
                    (arrival, arrivalIndex) = (leg, index)
                }
            } else {
                (arrival, arrivalIndex) = (legs.last, legs.count)
            }
        }
        if isLast {
            if knowsLegs {
                if let index = entries.indices.last(where: { $0 > 0 && entries[$0].isLeg && !entries[$0 - 1].isLeg }), case .leg(let leg) = entries[index] {
                    (departure, departureIndex) = (leg, index)
                }
            } else {
                (departure, departureIndex) = (legs.first, entries.count)
            }
        }
    }

    /// Nil when the plan has only stops without a time, and a leg that is not one of its entries.
    static func inOrder(_ stops: [TripPlan.Stop], _ legs: [TripLeg]) -> [Entry]? {
        typealias Planned = (order: Int, time: Date?, entry: Entry)
        let planned: [Planned] = (stops.enumerated().map { ($1.order ?? $0, $1.time.starts ?? $1.time.ends, .stop($1)) }
            + legs.compactMap { leg in leg.order.map { ($0, leg.time.starts ?? leg.time.ends, .leg(leg)) } }).sorted { $0.order < $1.order }
        let others = legs.filter { $0.order == nil }

        // Each entry with a time, together with those that keep their place beside it.
        var groups: [(time: Date, entries: [Entry])] = [], leading: [Entry] = []
        for item in planned {
            if let time = item.time {
                groups.append((time, leading + [item.entry]))
                leading = []
            } else if groups.isEmpty {
                leading.append(item.entry)
            } else {
                groups[groups.count - 1].entries.append(item.entry)
            }
        }
        if groups.isEmpty, !leading.isEmpty { return others.isEmpty ? leading : nil }
        groups += others.map { ($0.time.starts ?? $0.position, [.leg($0)]) }
        return groups.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.flatMap(\.element.entries)
    }

    /// Adds the stations once their coordinates are known.
    func with(arrival: RoutePoint?, departure: RoutePoint?) -> DayOutline {
        var new = self
        // The later index first, so that the other one stays right.
        let stations = [(arrivalIndex, arrival), (departureIndex, departure)].compactMap { index, point in point.map { (index, $0) } }
        for (index, point) in stations.sorted(by: { $0.0 > $1.0 }) { new.entries.insert(.station(point), at: index) }
        return new
    }

    /// Puts the stops with coordinates into this order. Every other entry keeps its place.
    func reordered(_ names: [String]) -> DayOutline {
        let slots = entries.indices.filter { entries[$0].stop?.point != nil }
        let stops = Dictionary(slots.map { (entries[$0].stop!.name, entries[$0]) }) { first, _ in first }
        guard slots.count == names.count, Set(names) == Set(stops.keys) else { return self }
        var new = self
        for (slot, name) in zip(slots, names) { new.entries[slot] = stops[name]! }
        return new
    }

    /// The ways to look up: from each place with coordinates to the next one. A leg cuts the way, because it ends somewhere else.
    var ways: [(from: Int, to: Int)] {
        var ways: [(Int, Int)] = [], last: Int?
        for (index, entry) in entries.enumerated() {
            if entry.isLeg {
                if knowsLegs { last = nil }
            } else if let point = entry.point {
                if let last, entries[last].point?.name != point.name { ways.append((last, index)) }
                last = index
            }
        }
        return ways
    }

    /// The order of the stops with the shortest way. Nil when times or a leg between the stops fix the order, or when it saves little.
    var shorterOrder: [String]? {
        let slots = entries.indices.filter { entries[$0].stop?.point != nil }
        guard let first = slots.first, let last = slots.last, entries.allSatisfy({ $0.stop?.time.isUnknown ?? true }),
              !knowsLegs || !entries[first...last].contains(where: \.isLeg) else { return nil }
        let start = ways.first { $0.to == first }.flatMap { entries[$0.from].point }, end = ways.first { $0.from == last }.flatMap { entries[$0.to].point }
        return TripPlan.shorterOrder(slots.compactMap { entries[$0].point }, from: start, to: end)?.map(\.name)
    }

    /// - Parameter routes: by `TripRoute.id`.
    func rows(_ routes: [String: TripRoute]) -> [DayRow] {
        var routeTo: [Int: (from: Int, route: TripRoute)] = [:]
        for way in ways {
            guard let from = entries[way.from].point, let to = entries[way.to].point, let route = routes["\(from.name)>\(to.name)"] else { continue }
            routeTo[way.to] = (way.from, route)
        }
        let starts = Set(routeTo.values.map(\.from))
        var rows: [DayRow] = [], number = 0, above: Int?
        for (index, entry) in entries.enumerated() {
            let content: DayRow.Content
            switch entry {
            case .leg(let leg): content = .leg(leg)
            case .stop(let stop):
                number += 1
                content = .stop(stop, number: number)
            case .station(let point):
                content = .station(point)
            case .stay(let stay, let isOnlyStart):
                if isOnlyStart, !starts.contains(index) { continue }
                content = .stay(isOnlyStart ? TripPlan.Stop(name: stay.name, summary: nil, kind: stay.kind, latitude: stay.latitude, longitude: stay.longitude) : stay)
            }
            let way = routeTo[index]
            rows.append(DayRow(id: index, content: content, route: way?.route, routeStart: way.flatMap { $0.from == above ? nil : $0.route.from.name }))
            above = index
        }
        return rows
    }
}
