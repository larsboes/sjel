import Foundation
@testable import SjelKit
import Testing

struct TripRouteTests {
    private let a = RoutePoint(name: "A", latitude: 50, longitude: 7), b = RoutePoint(name: "B", latitude: 50, longitude: 7.1)
    private let c = RoutePoint(name: "C", latitude: 50, longitude: 7.2)

    private func plan(walk: Int?, ride: Int) -> Data {
        let direct = walk.map { #"[{"duration": \#($0), "legs": [{"mode": "WALK", "duration": \#($0), "from": {"name": "START"}, "to": {"name": "END"}}]}]"# } ?? "[]"
        return Data(#"""
        {"direct": \#(direct), "itineraries": [{"duration": \#(ride), "legs": [
          {"mode": "WALK", "duration": 300, "from": {"name": "START"}, "to": {"name": "X"}},
          {"mode": "SUBWAY", "displayName": "District", "duration": 600, "from": {"name": "X"}, "to": {"name": "Tower Hill Underground Station"}}]}]}
        """#.utf8)
    }

    @Test func walksWhenItIsShortOrHardlySlower() throws {
        #expect(try RailAPI.bestRoute(from: a, to: b, plan: plan(walk: 800, ride: 300))?.steps.map(\.text) == ["Walk 13 min"])
        #expect(try RailAPI.bestRoute(from: a, to: b, plan: plan(walk: 1700, ride: 1500))?.steps.count == 1)
        let ride = try #require(try RailAPI.bestRoute(from: a, to: b, plan: plan(walk: 3000, ride: 900)))
        #expect(ride.steps.map(\.text) == ["Walk 5 min", "District to Tower Hill, 10 min"])
        #expect(ride.minutes == 15)
        #expect(ride.summary == "15 min · District")
        #expect(try RailAPI.bestRoute(from: a, to: b, plan: Data(#"{"itineraries": []}"#.utf8)) == nil)
    }

    @Test func suggestsAnOrderOnlyForAClearDetour() {
        #expect(TripPlan.shorterOrder([b, a, c], from: a, to: c) == nil || TripPlan.shorterOrder([b, a, c], from: a, to: c) == [a, b, c])
        #expect(TripPlan.shorterOrder([c, b], from: a, to: nil) == [b, c])
        #expect(TripPlan.shorterOrder([b, c], from: a, to: nil) == nil)
    }

    @Test func readsTheEncodedPath() {
        // The example of Google's format description.
        let points = RailAPI.decode("_p~iF~ps|U_ulLnnqC_mqNvxq`@", precision: 5)
        #expect(points.map(\.latitude) == [38.5, 40.7, 43.252])
        #expect(points.map(\.longitude) == [-120.2, -120.95, -126.453])
    }

    @Test func looksUpNoRouteForAPastDay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(TripPlan.routeTime(for: now, now: now) == now)
        #expect(TripPlan.routeTime(for: now.addingTimeInterval(-3 * 86400), now: now) == nil)
        #expect(TripPlan.routeTime(for: now.addingTimeInterval(3 * 86400), now: now) != nil)
    }
}
