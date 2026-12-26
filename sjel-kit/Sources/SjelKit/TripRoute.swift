import Foundation

/// A place with coordinates on the way: a stop, the hotel or the station you arrive at.
public struct RoutePoint: Hashable, Sendable {
    public let name: String
    public let latitude: Double
    public let longitude: Double

    public init(name: String, latitude: Double, longitude: Double) {
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Metres on the earth's surface.
    public func distance(to other: RoutePoint) -> Double {
        let radians = Double.pi / 180
        let north = (other.latitude - latitude) * radians, east = (other.longitude - longitude) * radians
        let a = pow(sin(north / 2), 2) + cos(latitude * radians) * cos(other.latitude * radians) * pow(sin(east / 2), 2)
        return 2 * 6_371_000 * asin(min(1, sqrt(a)))
    }
}

/// How to get from one place to the next: on foot, or by the lines to take.
public struct TripRoute: Identifiable, Equatable, Sendable {
    public struct Step: Equatable, Sendable {
        public let isWalk: Bool
        public let systemImage: String
        /// "District", "ICE 100". Nil for a walk.
        public let line: String?
        public let from: String
        public let to: String
        public let minutes: Int
        public let path: [RoutePoint]

        /// "Walk 14 min" or "District to Tower Hill, 18 min".
        public var text: String { isWalk ? "Walk \(minutes) min" : "\(line ?? "Ride") to \(to), \(minutes) min" }
    }

    public var id: String { "\(from.name)>\(to.name)" }
    public let from: RoutePoint
    public let to: RoutePoint
    public let steps: [Step]
    public let minutes: Int

    /// "Walk 21 min" or "32 min · District, Elizabeth line".
    public var summary: String {
        let lines = steps.compactMap(\.line)
        return lines.isEmpty ? "Walk \(minutes) min" : "\(minutes) min · \(lines.joined(separator: ", "))"
    }

    /// The icon of the first ride, else of the walk.
    public var systemImage: String { (steps.first { !$0.isWalk } ?? steps.first)?.systemImage ?? "figure.walk" }
}

extension TripPlan.Stop {
    public var point: RoutePoint? {
        guard let latitude, let longitude else { return nil }
        return RoutePoint(name: name, latitude: latitude, longitude: longitude)
    }
}

extension TripPlan {
    /// When to look up connections: now for today, 10:00 for a later day, nil for a past one.
    public static func routeTime(for day: Date, now: Date = .now, calendar: Calendar = .current) -> Date? {
        if calendar.isDate(day, inSameDayAs: now) { return now }
        return day > now ? calendar.date(bySettingHour: 10, minute: 0, second: 0, of: day) : nil
    }

    /// The order of `stops` with the shortest straight-line way between `start` and `end`, when it is at least a fifth shorter.
    public static func shorterOrder(_ stops: [RoutePoint], from start: RoutePoint?, to end: RoutePoint?) -> [RoutePoint]? {
        guard (2...7).contains(stops.count) else { return nil }
        func length(_ order: [RoutePoint]) -> Double {
            let all = [start].compactMap { $0 } + order + [end].compactMap { $0 }
            return zip(all, all.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
        }
        var best = stops, bestLength = length(stops)
        func permute(_ order: inout [RoutePoint], _ index: Int) {
            if index == order.count {
                let candidate = length(order)
                if candidate < bestLength { (best, bestLength) = (order, candidate) }
                return
            }
            for other in index..<order.count {
                order.swapAt(index, other)
                permute(&order, index + 1)
                order.swapAt(index, other)
            }
        }
        var order = stops
        permute(&order, 0)
        return bestLength < length(stops) * 0.8 ? best : nil
    }
}

extension RailAPI {
    private struct Itineraries: Decodable {
        struct Itinerary: Decodable {
            let duration: Double
            let legs: [Leg]

            /// Seconds, with five minutes on top for each change.
            var cost: Double { duration + 300 * Double(max(0, legs.count { $0.mode != "WALK" } - 1)) }
        }
        struct Leg: Decodable {
            struct Place: Decodable { let name: String? }
            struct Geometry: Decodable { let points: String; let precision: Int? }
            let mode: String
            let displayName: String?
            let routeShortName: String?
            let routeLongName: String?
            let duration: Double
            let from: Place
            let to: Place
            let legGeometry: Geometry?
            let cancelled: Bool?

            /// What the sign says. A long-distance train needs its number. Elsewhere a name like "XR185300" is internal.
            var lineName: String? {
                if ["HIGHSPEED_RAIL", "LONG_DISTANCE", "NIGHT_RAIL"].contains(mode) { return displayName ?? routeShortName }
                let names = [routeShortName, displayName, routeLongName].compactMap { $0 }.filter { !$0.isEmpty }
                return names.first { $0.wholeMatch(of: /[A-Z]*\d{5,}/) == nil } ?? names.first
            }
        }
        let direct: [Itinerary]?
        let itineraries: [Itinerary]
    }

    /// The best way between two places, or nil when the service knows none for that time.
    public static func route(from: RoutePoint, to: RoutePoint, at time: Date) async throws -> TripRoute? {
        try bestRoute(from: from, to: to, plan: await fetch("v5/plan", [
            "fromPlace": "\(from.latitude),\(from.longitude)", "toPlace": "\(to.latitude),\(to.longitude)",
            "time": time.formatted(.iso8601), "numItineraries": "3",
        ]))
    }

    /// A walk wins when it is short or hardly slower than a ride.
    static func bestRoute(from: RoutePoint, to: RoutePoint, plan data: Data) throws -> TripRoute? {
        let plan = try JSONDecoder().decode(Itineraries.self, from: data)
        let walk = plan.direct?.filter { $0.legs.allSatisfy { $0.mode == "WALK" } }.min { $0.duration < $1.duration }
        let ride = plan.itineraries.filter { $0.legs.allSatisfy { $0.cancelled != true } }.min { $0.cost < $1.cost }
        let walkWins = walk.map { $0.duration <= 15 * 60 || $0.duration <= (ride?.cost ?? .infinity) + 5 * 60 } ?? false
        guard let best = walkWins ? walk : ride else { return nil }
        let steps = best.legs.map { leg in
            let isWalk = leg.mode == "WALK"
            func name(_ place: Itineraries.Leg.Place, _ end: RoutePoint) -> String {
                ["START", "END"].contains(place.name ?? "END") ? end.name : (place.name ?? "")
                    .replacing(" Underground Station", with: "").replacing(/\s\([^)]*\)$/, with: "")
            }
            return TripRoute.Step(isWalk: isWalk, systemImage: symbol(leg.mode), line: isWalk ? nil : leg.lineName,
                                  from: name(leg.from, from), to: name(leg.to, to), minutes: max(1, Int((leg.duration / 60).rounded())),
                                  path: leg.legGeometry.map { decode($0.points, precision: $0.precision ?? 6) } ?? [])
        }
        return TripRoute(from: from, to: to, steps: steps.filter { !$0.isWalk || $0.minutes > 1 || steps.count == 1 },
                         minutes: max(1, Int((best.duration / 60).rounded())))
    }

    private static func symbol(_ mode: String) -> String {
        switch mode {
        case "WALK": "figure.walk"
        case "BUS", "COACH": "bus"
        case "SUBWAY": "tram.fill.tunnel"
        case "TRAM": "lightrail"
        case "FERRY": "ferry"
        default: "tram"
        }
    }

    /// Google's encoded polyline format.
    static func decode(_ encoded: String, precision: Int) -> [RoutePoint] {
        let scale = pow(10, Double(precision))
        var points: [RoutePoint] = [], values = [0, 0], axis = 0, shift = 0, result = 0
        for byte in encoded.utf8 {
            let chunk = Int(byte) - 63
            guard chunk >= 0, shift < 60 else { return points }
            result |= (chunk & 0x1F) << shift
            shift += 5
            if chunk < 0x20 {
                values[axis] += result & 1 == 1 ? ~(result >> 1) : result >> 1
                if axis == 1 { points.append(RoutePoint(name: "", latitude: Double(values[0]) / scale, longitude: Double(values[1]) / scale)) }
                (axis, shift, result) = (1 - axis, 0, 0)
            }
        }
        return points
    }
}

/// The routes of the selected day, looked up one after another. Both apps show them between the stops.
@MainActor @Observable
public final class DayRoutes {
    public private(set) var routes: [String: TripRoute] = [:]
    /// Set when the planned order makes a clear detour.
    public private(set) var shorterOrder: [String]?
    public private(set) var isLoading = false
    public private(set) var time: Date?
    private var cache: [String: TripRoute] = [:]
    private var stationsOfDay: (day: Date, arrival: RoutePoint?, departure: RoutePoint?)?
    private var stations: [String: RoutePoint] = [:]

    public init() {}

    public var totalMinutes: Int { routes.values.reduce(0) { $0 + $1.minutes } }

    /// Looks up the ways of the day in the order of `rows`. `usesShorterOrder` changes only what Sjel shows, never the plan.
    public func load(plan: TripPlan, day: TripPlan.Day, legs: [TripLeg], usesShorterOrder: Bool) async {
        reset(plan, day)
        guard let time else { return }
        isLoading = true
        defer { isLoading = false }
        var outline = DayOutline(plan: plan, day: day, legs: legs)
        let arrival = await station(outline.arrival?.to)
        var departure = outline.departure?.fromPoint
        if departure == nil { departure = await station(outline.departure?.from) }
        guard !Task.isCancelled else { return }
        stationsOfDay = (day.date, arrival, departure)
        outline = outline.with(arrival: arrival, departure: departure)
        shorterOrder = outline.shorterOrder
        if usesShorterOrder, let shorterOrder { outline = outline.reordered(shorterOrder) }
        await look(up: outline.ways.compactMap { way in
            guard let from = outline.entries[way.from].point, let to = outline.entries[way.to].point else { return nil }
            return (from, to)
        }, at: time)
    }

    /// The day in the order in which it happens, with the ways that are loaded.
    public func rows(plan: TripPlan, day: TripPlan.Day, legs: [TripLeg], usesShorterOrder: Bool) -> [DayRow] {
        var outline = DayOutline(plan: plan, day: day, legs: legs)
        if let stationsOfDay, stationsOfDay.day == day.date { outline = outline.with(arrival: stationsOfDay.arrival, departure: stationsOfDay.departure) }
        if usesShorterOrder, let shorterOrder { outline = outline.reordered(shorterOrder) }
        return outline.rows(routes)
    }

    private func reset(_ plan: TripPlan, _ day: TripPlan.Day) {
        (routes, shorterOrder, stationsOfDay) = ([:], nil, nil)
        time = TripPlan.routeTime(for: day.date, calendar: plan.calendar)
    }

    private func look(up ways: [(from: RoutePoint, to: RoutePoint)], at time: Date) async {
        // One request at a time, because volunteers run the service.
        for (from, to) in ways {
            let entry = "\(from.name)>\(to.name)"
            let cached = "\(entry)|\(Int(time.timeIntervalSince1970 / 900))"
            var route = cache[cached]
            if route == nil { route = try? await RailAPI.route(from: from, to: to, at: time) }
            guard !Task.isCancelled else { return }
            cache[cached] = route
            routes[entry] = route
        }
    }

    private func station(_ name: String?) async -> RoutePoint? {
        guard let name else { return nil }
        if let known = stations[name] { return known }
        let found = try? await RailAPI.stationPoint(named: name)
        stations[name] = found
        return found
    }
}
