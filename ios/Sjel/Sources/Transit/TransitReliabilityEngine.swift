import CoreLocation
import Foundation
import SjelKit

/// Native Swift P90/P95 transit reliability engine backed by Transitous (`RailAPI`)
/// and Autobahn GmbH (`verkehr.autobahn.de`). Zero third-party dependencies.
struct TransitLeg: Identifiable, Codable, Sendable, Equatable {
    let id: String
    let origin: String
    let destination: String
    let departure: Date?
    let arrival: Date?
    let lineName: String
    let product: String
    let walking: Bool
    let cancelled: Bool
    let departureDelayMin: Int
    let arrivalDelayMin: Int

    var isExclusiveTrack: Bool {
        if walking { return true }
        let p = product.lowercased()
        if p == "bus" { return false }
        let lower = lineName.lowercased()
        if lower.contains("bus") || lower.contains("sev") || lower.contains("ersatz") {
            return false
        }
        return true
    }
}

struct ScoredTransitRoute: Identifiable, Codable, Sendable, Equatable {
    enum Status: String, Codable, Sendable {
        case recommended
        case meetsDeadline
        case ok
        case risky
        case avoid
    }

    let id: String
    let status: Status
    let departure: Date?
    let arrival: Date?
    let p90Arrival: Date?
    let p95Arrival: Date?
    let legs: [TransitLeg]
    let legsSummary: String
    let scheduledMin: Int
    let p90Min: Int
    let p95Min: Int
    let transferConfidencePct: Int
    let exclusiveTrack: Bool
    let meetsDeadline: Bool?
    let weakestTransfer: String?
    let reasons: [String]
}

struct TransitSearchResult: Sendable {
    let origin: TransitStation
    let destination: TransitStation
    /// The configured road section, when it is closed now.
    let closedRoad: String?
    let congestionFactor: Double
    let headline: String
    let routes: [ScoredTransitRoute]
}

enum TransitReliabilityEngine {
    private struct AutobahnClosuresResponse: Decodable {
        struct Closure: Decodable {
            let title: String?
            let subtitle: String?
        }
        let closure: [Closure]?
    }

    private actor RoadCache {
        static let shared = RoadCache()
        private var cached: (fetchedAt: Date, closed: Bool)?
        private let ttl: TimeInterval = 15 * 60

        func status() async -> (closed: Bool, congestionFactor: Double) {
            let hour = Calendar.current.component(.hour, from: .now)
            let rush = (7...9).contains(hour) || (16...18).contains(hour)
            if let cached, Date().timeIntervalSince(cached.fetchedAt) < ttl {
                return (cached.closed, cached.closed ? (rush ? 2.6 : 2.2) : (rush ? 1.25 : 1.0))
            }
            guard let road = TransitConfig.current.road, let url = road.closures,
                  let data = try? await RailAPI.fetch(url),
                  let root = try? JSONDecoder().decode(AutobahnClosuresResponse.self, from: data),
                  let closures = root.closure else {
                return (false, rush ? 1.25 : 1.0)
            }
            let closed = closures.contains { item in
                let title = (item.title ?? "").lowercased()
                let sub = (item.subtitle ?? "").lowercased()
                return road.closureKeywords.contains { title.contains($0) || sub.contains($0) }
            }
            cached = (Date(), closed)
            return (closed, closed ? (rush ? 2.6 : 2.2) : (rush ? 1.25 : 1.0))
        }
    }

    static func resolveStation(query: String) async throws -> TransitStation {
        try await RailAPI.station(named: TransitConfig.current.station(for: query))
    }

    static func searchReliable(
        originQuery: String,
        destinationQuery: String,
        arriveBy: Date? = nil,
        confidenceTarget: Int = 90
    ) async throws -> TransitSearchResult {
        async let originTask = resolveStation(query: originQuery)
        async let destTask = resolveStation(query: destinationQuery)
        async let roadTask = fetchRoadStatus()

        let (origin, destination, road) = try await (originTask, destTask, roadTask)

        async let normalLegs = fetchJourneys(from: origin.id, to: destination.id, railOnly: false)
        async let railOnlyLegs = fetchJourneys(from: origin.id, to: destination.id, railOnly: true)

        let combined = (try await normalLegs) + ((try? await railOnlyLegs) ?? [])

        var seen = Set<String>()
        var unique: [[TransitLeg]] = []
        for legs in combined {
            let sig = "\(legs.first?.departure?.timeIntervalSince1970 ?? 0)|\(legs.last?.arrival?.timeIntervalSince1970 ?? 0)|\(legs.filter { !$0.walking }.map(\.lineName).joined(separator: "→"))"
            if seen.insert(sig).inserted {
                unique.append(legs)
            }
        }

        let scored = unique.map {
            score(legs: $0, congestionFactor: road.congestionFactor, closedRoad: road.closedRoad, arriveBy: arriveBy, confidenceTarget: confidenceTarget)
        }

        let sorted: [ScoredTransitRoute]
        if arriveBy != nil {
            sorted = scored.sorted { a, b in
                if (a.meetsDeadline ?? false) != (b.meetsDeadline ?? false) {
                    return a.meetsDeadline == true
                }
                if a.meetsDeadline == true {
                    return (a.departure ?? .distantPast) > (b.departure ?? .distantPast)
                }
                return a.p90Min < b.p90Min
            }
        } else {
            sorted = scored.sorted { a, b in
                if (a.status == .avoid) != (b.status == .avoid) {
                    return a.status != .avoid
                }
                if a.p90Min != b.p90Min { return a.p90Min < b.p90Min }
                return a.transferConfidencePct > b.transferConfidencePct
            }
        }

        let finalRoutes: [ScoredTransitRoute] = sorted.enumerated().map { idx, route in
            if idx == 0 && route.status != .avoid && route.meetsDeadline != false {
                return ScoredTransitRoute(
                    id: route.id,
                    status: .recommended,
                    departure: route.departure,
                    arrival: route.arrival,
                    p90Arrival: route.p90Arrival,
                    p95Arrival: route.p95Arrival,
                    legs: route.legs,
                    legsSummary: route.legsSummary,
                    scheduledMin: route.scheduledMin,
                    p90Min: route.p90Min,
                    p95Min: route.p95Min,
                    transferConfidencePct: route.transferConfidencePct,
                    exclusiveTrack: route.exclusiveTrack,
                    meetsDeadline: route.meetsDeadline,
                    weakestTransfer: route.weakestTransfer,
                    reasons: route.reasons
                )
            }
            return route
        }

        let headline: String
        if let top = finalRoutes.first, top.status == .recommended {
            let depStr = top.departure.map { $0.formatted(date: .omitted, time: .shortened) } ?? ""
            headline = "Take \(depStr) (\(top.legsSummary)) · \(top.p90Min)m P90 (\(top.transferConfidencePct)% conf)"
        } else if arriveBy != nil {
            headline = "No departure meets your deadline at P\(confidenceTarget) — leave earlier."
        } else {
            headline = "No reliable routes found."
        }

        return TransitSearchResult(
            origin: origin,
            destination: destination,
            closedRoad: road.closedRoad,
            congestionFactor: road.congestionFactor,
            headline: headline,
            routes: finalRoutes
        )
    }

    // MARK: - Scoring

    static func score(
        legs: [TransitLeg],
        congestionFactor: Double,
        closedRoad: String?,
        arriveBy: Date?,
        confidenceTarget: Int
    ) -> ScoredTransitRoute {
        let transit = legs.filter { !$0.walking }
        let cancelled = transit.contains(where: \.cancelled)
        let allExclusive = legs.allSatisfy(\.isExclusiveTrack)
        let dep = legs.first?.departure
        let arr = legs.last?.arrival
        let scheduledMin = (dep != nil && arr != nil) ? max(1, Int(round(arr!.timeIntervalSince(dep!) / 60))) : 0

        var roadExtra = 0.0
        var p90Buffer = 0.0
        var reasons: [String] = []
        if cancelled { reasons.append("Cancelled leg") }

        for leg in transit {
            let legMin = (leg.departure != nil && leg.arrival != nil)
                ? max(5.0, leg.arrival!.timeIntervalSince(leg.departure!) / 60.0)
                : 15.0
            if !leg.isExclusiveTrack {
                if congestionFactor > 1.0 {
                    roadExtra += legMin * (congestionFactor - 1.0)
                }
                p90Buffer += 9.0 * max(1.0, congestionFactor)
            } else {
                let p = leg.product.lowercased()
                if p == "suburban" || p == "subway" || p == "tram" {
                    p90Buffer += 2.5
                } else if p == "national" || p == "nationalexpress" || p == "express" {
                    p90Buffer += 11.0
                } else {
                    p90Buffer += 7.0
                }
            }
        }

        if !allExclusive {
            reasons.append(closedRoad.map {
                "\($0) closed · road bus/SEV penalty ×\(String(format: "%.1f", congestionFactor))"
            } ?? "Road-exposed bus/SEV leg")
        }

        var transferProb = 1.0
        var missedPenalty = 0.0
        var weakest: String?
        var weakestProb = 1.0

        for i in 0..<max(0, transit.count - 1) {
            let prev = transit[i]
            let next = transit[i + 1]
            if let pa = prev.arrival, let nd = next.departure {
                let gap = nd.timeIntervalSince(pa) / 60.0
                let slip = prev.isExclusiveTrack ? 0.0 : roadExtra * 0.5
                let eff = gap - 3.0 - slip
                let pCatch = max(0.05, min(0.98, 1.0 / (1.0 + exp(-0.5 * (eff - 3.0)))))
                transferProb *= pCatch
                if pCatch < weakestProb {
                    weakestProb = pCatch
                    weakest = "\(prev.destination) (\(Int(round(gap)))m gap, \(Int(round(pCatch * 100)))%)"
                }
                if pCatch < 0.75 {
                    let headway = headwayMinutes(for: next.product)
                    missedPenalty += (1.0 - pCatch) * headway
                    reasons.append("Tight transfer at \(prev.destination) (\(Int(round(gap)))m)")
                }
            }
        }
        if cancelled { transferProb = 0.0 }

        let expectedMin = Int(round(Double(scheduledMin) + roadExtra))
        let p90Min = Int(round(Double(expectedMin) + p90Buffer + missedPenalty))
        let p95Min = Int(round(Double(expectedMin) + p90Buffer * 1.35 + missedPenalty * 1.3))
        let confPct = Int(round(transferProb * 100))

        let p90Arr = dep.map { $0.addingTimeInterval(Double(p90Min) * 60) }
        let p95Arr = dep.map { $0.addingTimeInterval(Double(p95Min) * 60) }

        var meets: Bool? = nil
        if let arriveBy {
            let target = confidenceTarget >= 95 ? p95Arr : p90Arr
            meets = !cancelled && (target.map { $0 <= arriveBy } ?? false)
        }

        let status: ScoredTransitRoute.Status
        if cancelled {
            status = .avoid
        } else if meets == true {
            status = .meetsDeadline
        } else if meets == false || confPct < 60 {
            status = .risky
        } else {
            status = .ok
        }

        if allExclusive && reasons.isEmpty {
            reasons.append("Dedicated rail right-of-way (immune to bridge traffic)")
        }

        let summary = transit.map(\.lineName).filter { !$0.isEmpty }.joined(separator: " → ")
        return ScoredTransitRoute(
            id: UUID().uuidString,
            status: status,
            departure: dep,
            arrival: arr,
            p90Arrival: p90Arr,
            p95Arrival: p95Arr,
            legs: legs,
            legsSummary: summary.isEmpty ? "Direct" : summary,
            scheduledMin: scheduledMin,
            p90Min: p90Min,
            p95Min: p95Min,
            transferConfidencePct: confPct,
            exclusiveTrack: allExclusive,
            meetsDeadline: meets,
            weakestTransfer: weakest,
            reasons: reasons
        )
    }

    private static func headwayMinutes(for product: String) -> Double {
        switch product.lowercased() {
        case "subway", "tram": 10
        case "suburban", "bus": 20
        case "regional", "regionalexp": 30
        default: 60
        }
    }

    // MARK: - Networking

    private struct Plan: Decodable {
        struct Itinerary: Decodable { let legs: [Leg] }
        struct Leg: Decodable {
            struct Place: Decodable { let name: String? }
            let mode: String
            let displayName: String?
            let routeShortName: String?
            let cancelled: Bool?
            let startTime: Date
            let endTime: Date
            let scheduledStartTime: Date?
            let scheduledEndTime: Date?
            let from: Place
            let to: Place
        }
        let itineraries: [Itinerary]
    }

    /// The service's modes as the products that `score` knows.
    private static let products = [
        "HIGHSPEED_RAIL": "nationalExpress", "LONG_DISTANCE": "national", "NIGHT_RAIL": "national",
        "REGIONAL_FAST_RAIL": "regional", "REGIONAL_RAIL": "regional", "SUBURBAN": "suburban",
        "SUBWAY": "subway", "TRAM": "tram", "BUS": "bus", "COACH": "bus",
    ]

    private static func fetchJourneys(from: String, to: String, railOnly: Bool) async throws -> [[TransitLeg]] {
        var query = ["fromPlace": from, "toPlace": to, "numItineraries": "6"]
        if railOnly { query["transitModes"] = "RAIL,SUBWAY,TRAM" }
        return try journeys(from: await RailAPI.fetch("v5/plan", query))
    }

    static func journeys(from data: Data) throws -> [[TransitLeg]] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func delay(_ time: Date, _ scheduled: Date?) -> Int { scheduled.map { Int((time.timeIntervalSince($0) / 60).rounded()) } ?? 0 }
        return try decoder.decode(Plan.self, from: data).itineraries.filter { !$0.legs.isEmpty }.map { itinerary in
            itinerary.legs.enumerated().map { index, leg in
                let walking = leg.mode == "WALK"
                let origin = leg.from.name ?? ""
                let line = walking ? "Walk" : leg.routeShortName ?? leg.displayName ?? ""
                return TransitLeg(
                    id: "\(index)-\(origin)-\(line)", origin: origin, destination: leg.to.name ?? "",
                    departure: leg.startTime, arrival: leg.endTime, lineName: line,
                    product: products[leg.mode] ?? leg.mode.lowercased(), walking: walking, cancelled: leg.cancelled ?? false,
                    departureDelayMin: delay(leg.startTime, leg.scheduledStartTime), arrivalDelayMin: delay(leg.endTime, leg.scheduledEndTime)
                )
            }
        }
    }

    private static func fetchRoadStatus() async -> (closedRoad: String?, congestionFactor: Double) {
        let status = await RoadCache.shared.status()
        return (status.closed ? TransitConfig.current.road?.name : nil, status.congestionFactor)
    }
}

/// One-shot GPS helper to resolve the user's nearest transit stop from anywhere.
@MainActor
@Observable
final class TransitLocationFetcher {
    private var activeTask: Task<CLLocationCoordinate2D, Error>?

    func requestCurrentCoordinate() async throws -> CLLocationCoordinate2D {
        if let activeTask { return try await activeTask.value }
        let task = Task<CLLocationCoordinate2D, Error> { @MainActor in
            defer { self.activeTask = nil }
            let session = CLServiceSession(authorization: .whenInUse)
            defer { session.invalidate() }
            let unavailable = NSError(
                domain: "Transit",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Could not determine current location."]
            )
            // Indoors or underground the stream can yield no fix forever, so give up after 15 s.
            return try await withThrowingTaskGroup(of: CLLocationCoordinate2D.self) { group in
                group.addTask {
                    for try await update in CLLocationUpdate.liveUpdates() {
                        if let location = update.location { return location.coordinate }
                        if update.authorizationDenied || update.authorizationDeniedGlobally {
                            throw NSError(
                                domain: "Transit",
                                code: 1,
                                userInfo: [NSLocalizedDescriptionKey: "Location permission is disabled for Sjel."]
                            )
                        }
                    }
                    throw unavailable
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(15))
                    throw unavailable
                }
                defer { group.cancelAll() }
                guard let coordinate = try await group.next() else { throw unavailable }
                return coordinate
            }
        }
        activeTask = task
        return try await task.value
    }
}
