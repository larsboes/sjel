import Foundation

public struct TransitStation: Sendable, Equatable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// Public transport data from Transitous (https://transitous.org/api/), run by volunteers. Keep requests few and link `sources`.
/// A request holds stations and a time, nothing about the traveller.
public enum RailAPI {
    /// The page the service asks each client to link.
    public static let sources = URL(string: "https://transitous.org/sources/")!

    private struct Place: Decodable {
        let id: String?
        let name: String?
        let lat: Double?
        let lon: Double?
    }

    public static func station(named name: String) async throws -> TransitStation {
        try await place("v1/geocode", ["text": name, "type": "STOP"], missing: "Could not find station '\(name)'.")
    }

    public static func nearestStation(latitude: Double, longitude: Double) async throws -> TransitStation {
        try await place("v1/reverse-geocode", ["place": "\(latitude),\(longitude)", "type": "STOP"], missing: "No nearby transit stop found.")
    }

    /// The station with its position. An airport code in brackets does not help the search.
    public static func stationPoint(named name: String) async throws -> RoutePoint? {
        let query = name.replacing(/\s*\([A-Z]{3}\)$/, with: "")
        let data = try await fetch("v1/geocode", ["text": query, "type": "STOP"])
        guard let first = try JSONDecoder().decode([Place].self, from: data).first, let latitude = first.lat, let longitude = first.lon else { return nil }
        return RoutePoint(name: name, latitude: latitude, longitude: longitude)
    }

    private static func place(_ path: String, _ query: [String: String], missing: String) async throws -> TransitStation {
        let places = try JSONDecoder().decode([Place].self, from: await fetch(path, query))
        guard let first = places.first, let id = first.id, let name = first.name else {
            throw NSError(domain: "Transit", code: 2, userInfo: [NSLocalizedDescriptionKey: missing])
        }
        return TransitStation(id: id, name: name)
    }

    public static func fetch(_ path: String, _ query: [String: String]) async throws -> Data {
        var components = URLComponents(string: "https://api.transitous.org/api/\(path)")!
        components.queryItems = query.map { name, value in URLQueryItem(name: name, value: value) }
        // A station name can hold "+", which a server reads as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return try await fetch(components.url!)
    }

    public static func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("transit-client/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw NSError(domain: "Transit", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Transit API HTTP \(http.statusCode)"])
        }
        return data
    }

    // MARK: - Booked trains

    private struct Departures: Decodable {
        struct Entry: Decodable {
            struct Stop: Decodable {
                let scheduledDeparture: Date?
                let departure: Date?
                let track: String?
                let scheduledTrack: String?
                let cancelled: Bool?
            }
            let place: Stop
            let realTime: Bool?
            let cancelled: Bool?
            let tripCancelled: Bool?
            let displayName: String?
            let tripShortName: String?
            let routeShortName: String?
        }
        let stopTimes: [Entry]
    }

    /// Finds the booked train among the departures of its origin: live delay, platform and cancellation.
    static func track(_ leg: BookedLeg) async -> BookedLegLiveStatus {
        guard let station = try? await station(named: leg.origin),
              let data = try? await fetch("v5/stoptimes", [
                  "stopId": station.id, "n": "80",
                  "time": leg.departs.addingTimeInterval(-10 * 60).formatted(.iso8601),
              ]) else { return .scheduled(leg) }
        return status(of: leg, departures: data) ?? .scheduled(leg)
    }

    /// Nil when the train is not in the list or has no live data.
    static func status(of leg: BookedLeg, departures data: Data) -> BookedLegLiveStatus? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func normalized(_ name: String) -> String { name.lowercased().filter { !$0.isWhitespace } }
        let code = normalized(leg.code)
        // Ignore runs more than 20 minutes away from the booked departure.
        let distance = { (entry: Departures.Entry) in entry.place.scheduledDeparture.map { abs($0.timeIntervalSince(leg.departs)) } ?? .infinity }
        guard let entry = try? decoder.decode(Departures.self, from: data).stopTimes
            .filter({ entry in
                distance(entry) <= 20 * 60 && [entry.displayName, entry.tripShortName, entry.routeShortName].contains { $0.map(normalized) == code }
            })
            .min(by: { distance($0) < distance($1) }) else { return nil }
        let stop = entry.place
        let cancelled = entry.cancelled == true || entry.tripCancelled == true || stop.cancelled == true
        guard entry.realTime == true || cancelled else { return nil }
        let delay = max(0, Int(((stop.departure ?? leg.departs).timeIntervalSince(stop.scheduledDeparture ?? leg.departs) / 60).rounded()))
        return BookedLegLiveStatus(
            code: leg.code, delayMin: delay, cancelled: cancelled, platform: stop.track ?? stop.scheduledTrack,
            platformChanged: stop.track != nil && stop.scheduledTrack != nil && stop.track != stop.scheduledTrack,
            zugbindungLifted: cancelled || delay >= 20,
            expectedArrival: leg.arrives.addingTimeInterval(Double(delay) * 60)
        )
    }
}
