import Foundation
@testable import SjelKit
import Testing

struct BookedLegTests {
    private static let leg = BookedLeg(id: "x", mode: .train, tripName: "Sample", noteRelativePath: "Sample.md", code: "ICE 100",
                                       origin: "Alpha", destination: "Beta", departs: Date(timeIntervalSince1970: 1_000_000),
                                       arrives: Date(timeIntervalSince1970: 1_007_200))

    @Test func asksForLiveDataOnlyAroundTheJourney() {
        #expect(!Self.leg.wantsLiveStatus(now: Self.leg.departs.addingTimeInterval(-24 * 3600)))
        #expect(Self.leg.wantsLiveStatus(now: Self.leg.departs.addingTimeInterval(-3600)))
        #expect(Self.leg.wantsLiveStatus(now: Self.leg.arrives.addingTimeInterval(3600)), "a late train is still under way")
        #expect(!Self.leg.wantsLiveStatus(now: Self.leg.arrives.addingTimeInterval(4 * 3600)))
    }

    @Test func aLateTrainStaysNextUntilItsLiveArrival() {
        let legs = [Self.leg]
        let late = BookedLegLiveStatus(code: "ICE 100", delayMin: 30, cancelled: false, platform: nil, platformChanged: false,
                                       zugbindungLifted: true, expectedArrival: Self.leg.arrives.addingTimeInterval(1800))
        let after = Self.leg.arrives.addingTimeInterval(600)
        #expect(legs.next(now: after) == nil)
        #expect(legs.next(live: late, now: after) == Self.leg)
        #expect(legs.next(live: late, now: Self.leg.arrives.addingTimeInterval(1900)) == nil)
        #expect(legs.underWay(now: after) == nil)
        #expect(legs.underWay(live: late, now: after) == Self.leg)
        #expect(legs.underWay(live: late, now: Self.leg.arrives.addingTimeInterval(1900)) == nil)
        #expect(legs.underWay(live: late, now: Self.leg.departs.addingTimeInterval(-60)) == nil)
    }

    @Test func onlyALateRunOfTheSameLegMovesTheArrival() {
        func status(_ code: String, minutes: Double, cancelled: Bool = false) -> BookedLegLiveStatus {
            BookedLegLiveStatus(code: code, delayMin: 0, cancelled: cancelled, platform: nil, platformChanged: false,
                                zugbindungLifted: false, expectedArrival: Self.leg.arrives.addingTimeInterval(minutes * 60))
        }
        #expect(Self.leg.arrival(live: status("ICE 100", minutes: 30)) == Self.leg.arrives.addingTimeInterval(1800))
        #expect(Self.leg.arrival(live: status("ICE 100", minutes: -5)) == Self.leg.arrives)
        #expect(Self.leg.arrival(live: status("ICE 200", minutes: 30)) == Self.leg.arrives)
        #expect(Self.leg.arrival(live: status("ICE 100", minutes: 30, cancelled: true)) == Self.leg.arrives)
        #expect(Self.leg.arrival(live: nil) == Self.leg.arrives)
    }

    @Test func statusReadsAsOneWord() {
        #expect(BookedLegLiveStatus.scheduled(Self.leg).headline == "On time")
        #expect(!BookedLegLiveStatus.scheduled(Self.leg).isLive)
    }

    @Test func readsDelayAndPlatformOfTheBookedTrainOnly() throws {
        // 1970-01-12T13:46:40Z is `leg.departs`.
        let json = """
        {"stopTimes": [
          {"displayName": "ICE 200", "realTime": true, "place": {"scheduledDeparture": "1970-01-12T13:46:40Z", "departure": "1970-01-12T13:46:40Z", "track": "1"}},
          {"displayName": "ICE 100", "realTime": true, "place": {"scheduledDeparture": "1970-01-12T13:46:40Z", "departure": "1970-01-12T14:08:40Z", "track": "7", "scheduledTrack": "6"}}
        ]}
        """
        let status = try #require(RailAPI.status(of: Self.leg, departures: Data(json.utf8)))
        #expect(status.delayMin == 22 && status.platform == "7" && status.platformChanged && status.zugbindungLifted)
        #expect(status.headline == "+22 min")
        #expect(RailAPI.status(of: Self.leg, departures: Data(json.replacing("true", with: "false").utf8)) == nil, "no live data")
    }
}
