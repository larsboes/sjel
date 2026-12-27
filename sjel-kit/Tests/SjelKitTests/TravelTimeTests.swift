import Foundation
import Testing
@testable import SjelKit

struct TravelTimeTests {
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 3600)!
        return cal
    }()

    private func date(hour: Int, minute: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: hour, minute: minute))!
    }

    @Test func leaveByAdviceSubtractsTravelAndBuffer() {
        let dep = date(hour: 10, minute: 0)
        let advice = LeaveByAdvice(departure: dep, travelMinutes: 18, bufferMinutes: 10)
        #expect(advice.leaveBy == date(hour: 9, minute: 32))
        #expect(advice.headline(now: date(hour: 9, minute: 2), calendar: calendar) == "Leave in 30 min")
        #expect(advice.headline(now: date(hour: 9, minute: 35), calendar: calendar) == "Leave now")
        #expect(advice.detail() == "18 min to station · 10 min buffer")
    }

    @Test func connectionStatusIsHonestWhenUnconfirmed() {
        let arrives = date(hour: 14, minute: 22)
        let nextDep = date(hour: 14, minute: 30)

        let confirmed = ConnectionStatus.evaluate(firstArrives: arrives, nextDeparts: nextDep, arrivalIsConfirmed: true)
        #expect(confirmed.verdict == .comfortable)
        #expect(confirmed.summary == "8 min to change")

        let tight = ConnectionStatus.evaluate(firstArrives: date(hour: 14, minute: 27), nextDeparts: nextDep, arrivalIsConfirmed: true)
        #expect(tight.verdict == .tight)

        let unconfirmed = ConnectionStatus.evaluate(firstArrives: arrives, nextDeparts: nextDep, arrivalIsConfirmed: false)
        #expect(unconfirmed.verdict == .uncertain)
        #expect(unconfirmed.summary.contains("Maybe"))

        let missed = ConnectionStatus.evaluate(firstArrives: date(hour: 14, minute: 35), nextDeparts: nextDep, arrivalIsConfirmed: true)
        #expect(missed.verdict == .likelyMissed)

        #expect(ConnectionStatus.zugbindungHint(expectedDestinationDelayMin: nil, departureDelayMin: 25)?.contains("maybe") == true)
        #expect(ConnectionStatus.zugbindungHint(expectedDestinationDelayMin: 10, departureDelayMin: 25) == nil)
        #expect(ConnectionStatus.zugbindungHint(expectedDestinationDelayMin: 65, departureDelayMin: 65, isInternational: true) != nil)
    }

    @Test func leaveByCountsToTheDoorAndKeepsTheDeparture() {
        let advice = LeaveByAdvice(departure: date(hour: 10, minute: 0), travelMinutes: 18, bufferMinutes: 10)
        func moment(_ hour: Int, _ minute: Int, departs: Date? = nil) -> Moment? {
            MomentComposer.compose(MomentContext(now: date(hour: hour, minute: minute), calendar: calendar, place: .away,
                                                 nextDeparture: .init(title: "Alpha → Beta", start: departs ?? advice.departure), leaveBy: advice)).first { $0.kind == .departure }
        }
        #expect(moment(9, 2)?.title == "Leave in 30 min")
        #expect(moment(9, 2)?.detail?.contains("18 min to station") == true)
        #expect(moment(9, 40)?.title == "Leave now")
        #expect(moment(8, 40)?.prominence == .lead, "80 min to the train, but 52 min to the door")
        #expect(moment(9, 2, departs: date(hour: 9, minute: 50))?.title == "Departs in 48 min", "Advice for another time does not count")
    }

    @Test func adviceNeedsAWayToTheStation() async {
        let station = RoutePoint(name: "Alpha", latitude: 50, longitude: 7), departure = date(hour: 10, minute: 0)
        func advice(_ latitude: Double, _ minutes: Int? = 20) async -> LeaveByAdvice? {
            await LeaveByAdvice.make(departure: departure, from: RoutePoint(name: "Here", latitude: latitude, longitude: 7), to: station, buffer: 10) { _, _, _ in minutes }
        }
        #expect(await advice(50.05)?.leaveBy == date(hour: 9, minute: 30))
        #expect(await advice(50.001) == nil, "At the station")
        #expect(await advice(52) == nil, "In another city")
        #expect(await advice(50.05, nil) == nil)
    }

    @Test func theNextTrainShowsTheMinutesToChange() {
        func leg(_ code: String, _ mode: LegMode, _ from: String, _ to: String, _ departs: Date, _ arrives: Date) -> TripLeg {
            TripLeg(BookedLeg(id: code, mode: mode, tripName: "Sample", noteRelativePath: nil, code: code, origin: from, destination: to, departs: departs, arrives: arrives))
        }
        func live(_ code: String, delay: Int, arrives: Date) -> BookedLegLiveStatus {
            BookedLegLiveStatus(code: code, delayMin: delay, cancelled: false, platform: nil, platformChanged: false, zugbindungLifted: false, expectedArrival: arrives)
        }
        let train = leg("ICE 100", .train, "Alpha", "Beta", date(hour: 12, minute: 0), date(hour: 14, minute: 10))
        let next = leg("RE 5", .train, "Beta", "Gamma", date(hour: 14, minute: 30), date(hour: 15, minute: 0))
        let late = live("ICE 100", delay: 12, arrives: date(hour: 14, minute: 22))
        #expect([train, next].connection(after: train, live: late)?.summary == "RE 5: Maybe 8 min to change (destination arrival unconfirmed)")
        #expect([train, next].connection(after: train, live: nil) == nil)
        #expect([train, next].connection(after: next, live: late) == nil)
        let elsewhere = leg("RE 5", .train, "Delta", "Gamma", date(hour: 14, minute: 30), date(hour: 15, minute: 0))
        #expect([train, elsewhere].connection(after: train, live: late) == nil)
        let flight = leg("ZZ 1", .flight, "Alpha", "Beta", date(hour: 12, minute: 0), date(hour: 14, minute: 10))
        #expect([flight, next].connection(after: flight, live: live("ZZ 1", delay: 12, arrives: date(hour: 14, minute: 22)))?.verdict == .comfortable)
    }
}
