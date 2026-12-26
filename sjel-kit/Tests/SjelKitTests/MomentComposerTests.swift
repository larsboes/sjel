import Foundation
import Testing
@testable import SjelKit

@Suite struct MomentComposerTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    /// 2026-12-15 at the given time, Berlin.
    static func at(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: hour, minute: minute))!
    }

    static func context(at now: Date, place: MomentContext.Place = .atMac) -> MomentContext {
        MomentContext(now: now, calendar: calendar, place: place)
    }

    @Test func emptyMorningAtMacOffersFocus() {
        let moments = MomentComposer.compose(Self.context(at: Self.at(9)))
        #expect(moments.map(\.kind) == [.focus])
        #expect(moments.allSatisfy { $0.prominence != .lead })
    }

    @Test func soonDepartureLeadsOverUrgentDecision() {
        var context = Self.context(at: Self.at(7))
        context.nextDeparture = .init(title: "RE 1 to Hannover", start: Self.at(7, 20), detail: "Platform 4")
        context.decisions = .init(count: 2, headline: "Rotate a key", urgent: true, firstID: "k1")
        let moments = MomentComposer.compose(context)
        #expect(moments.first?.kind == .departure)
        #expect(moments.first?.title == "Departs in 20 min")
        #expect(moments.filter { $0.prominence == .lead }.count == 1)
        #expect(moments.contains { $0.kind == .decisions }, "an urgent decision never drops out")
    }

    /// The composer knows when the train goes, not how long the way to the station takes.
    @Test func aDepartureNeverSaysWhenToLeave() {
        var context = Self.context(at: Self.at(7), place: .away)
        for minutes in [0, 1, 20, 60, 90, 300] {
            context.nextDeparture = .init(title: "Alpha → Beta", start: Self.at(7).addingTimeInterval(Double(minutes) * 60), detail: "ICE 100")
            let departure = MomentComposer.compose(context).first { $0.kind == .departure }
            #expect(departure != nil)
            #expect(![departure?.title, departure?.detail].contains { $0?.localizedCaseInsensitiveContains("leave") == true }, "\(minutes) min")
        }
    }

    @Test func tripUnderWayLeadsUntilArrival() {
        func moments(at now: Date) -> [Moment] {
            var context = Self.context(at: now, place: .away)
            context.tripUnderWay = .init(title: "Alpha → Beta", arrives: Self.at(12, 32), detail: "ICE 100")
            context.homelab = .init(nodesNeedingYou: 1, headline: "example-node: Offline", critical: true)
            return MomentComposer.compose(context)
        }
        let lead = moments(at: Self.at(11, 26)).first
        #expect(lead?.kind == .trip)
        #expect(lead?.prominence == .lead)
        #expect(lead?.title.contains("12:32") == true)
        #expect(lead?.detail == "1 h 6 min left · Alpha → Beta · ICE 100")
        #expect(lead?.route == .transit)
        #expect(!moments(at: Self.at(12, 32)).contains { $0.kind == .trip }, "The trip ends at its arrival")
    }

    @Test(arguments: [(20, Moment.Kind.departure), (45, .trip)])
    func connectionLeadsOnlyWhenItLeavesSoon(minutes: Int, lead: Moment.Kind) {
        var context = Self.context(at: Self.at(11), place: .away)
        context.tripUnderWay = .init(title: "Alpha → Beta", arrives: Self.at(11, 15))
        context.nextDeparture = .init(title: "Beta → Gamma", start: Self.at(11, minutes))
        let moments = MomentComposer.compose(context)
        #expect(moments.first?.kind == lead)
        #expect(moments.count { $0.prominence == .lead } == 1)
        #expect(Set(moments.map(\.kind)).isSuperset(of: [.departure, .trip]), "Both stay on Today")
    }

    @Test func urgentDecisionLeadsWithoutDeparture() {
        var context = Self.context(at: Self.at(14))
        context.decisions = .init(count: 1, headline: "Rotate a key", urgent: true, firstID: "k1")
        let lead = MomentComposer.compose(context).first
        #expect(lead?.kind == .decisions)
        #expect(lead?.prominence == .lead)
        #expect(lead?.action == Moment.Action(title: "Walk me through", route: .decision("k1")))
    }

    @Test func awayShowsDecisionsWithoutWalkThrough() {
        var context = Self.context(at: Self.at(14), place: .away)
        context.decisions = .init(count: 3, headline: "Decide on Chrome and 2 more")
        let decision = MomentComposer.compose(context).first { $0.kind == .decisions }
        #expect(decision?.action == nil)
        #expect(decision?.detail == "3 decisions")
    }

    @Test func unknownDecisionsAreSaidNotHidden() {
        var context = Self.context(at: Self.at(14))
        context.decisionsProblem = "Run a full scan"
        #expect(MomentComposer.compose(context).first?.kind == .decisionsUnknown)
    }

    @Test func eventLeadsOnlyWhenNear() {
        var context = Self.context(at: Self.at(10))
        context.nextEvent = .init(title: "Dentist", start: Self.at(11))
        #expect(MomentComposer.compose(context).first?.prominence == .lead)
        context.nextEvent = .init(title: "Dentist", start: Self.at(16))
        let event = MomentComposer.compose(context).first { $0.kind == .event }
        #expect(event?.prominence == .card)
        #expect(event?.detail == "At 16:00")
    }

    @Test func pastEventLeftOutTomorrowQuiet() {
        var context = Self.context(at: Self.at(22))
        context.nextEvent = .init(title: "Past", start: Self.at(21))
        #expect(!MomentComposer.compose(context).contains { $0.kind == .event })
        context.nextEvent = .init(title: "Work", start: Self.at(7, 30).addingTimeInterval(86_400))
        let event = MomentComposer.compose(context).first { $0.kind == .event }
        #expect(event?.prominence == .quiet)
        #expect(event?.detail == "Tomorrow at 07:30")
        context.nextEvent = .init(title: "Later", start: Self.at(9).addingTimeInterval(2 * 86_400))
        #expect(!MomentComposer.compose(context).contains { $0.kind == .event })
    }

    @Test func openTasksWithoutDeadlineStillShow() {
        var context = Self.context(at: Self.at(14))
        context.tasks = .init(open: 4, top: "Decide master program")
        let tasks = MomentComposer.compose(context).first { $0.kind == .tasks }
        #expect(tasks?.detail == "4 open tasks")
        #expect(tasks?.score == 35)
    }

    @Test func idlePlayerStaysInReachAtMacOnly() {
        let atMac = MomentComposer.compose(Self.context(at: Self.at(15)))
        #expect(atMac.map(\.kind) == [.playing])
        #expect(atMac.first?.detail == "Not playing")
        #expect(MomentComposer.compose(Self.context(at: Self.at(15), place: .away)).isEmpty)
    }

    @Test func oneListeningMomentAtMost() {
        var context = Self.context(at: Self.at(9))
        context.playing = "Relax"
        #expect(MomentComposer.compose(context).map(\.kind) == [.playing], "playing replaces the focus offer")
    }

    @Test func eveningWindsDownAndPlaybackIsQuietAndLast() {
        var context = Self.context(at: Self.at(22))
        context.playing = "Relax"
        context.missingAccess = ["Calendar"]
        let moments = MomentComposer.compose(context)
        #expect(moments.map(\.kind) == [.windDown, .access])
        #expect(moments.first?.detail == "Relax is playing")
        // On the phone the card sits on the Soundscape tab; the sleep plan is one level down.
        #expect(moments.first?.route == .sleep)
        #expect(moments.last?.title == "Sjel has no access to Calendar")
    }

    @Test func overdueTasksRankAboveDecisionCard() {
        var context = Self.context(at: Self.at(14))
        context.decisions = .init(count: 2, headline: "Decide")
        context.tasks = .init(overdue: 1, dueToday: 2, top: "Replace the recovery key")
        let kinds = MomentComposer.compose(context).map(\.kind)
        #expect(kinds.prefix(2) == [.tasks, .decisions])
        #expect(MomentComposer.compose(context).first?.detail == "1 overdue, 2 due today")
    }

    @Test func sameContextSameScreen() {
        var context = Self.context(at: Self.at(8))
        context.decisions = .init(count: 2, headline: "Decide")
        context.nextEvent = .init(title: "Work", start: Self.at(8, 30))
        #expect(MomentComposer.compose(context) == MomentComposer.compose(context))
    }

    @Test func durations() {
        #expect(MomentComposer.durationText(5) == "5 min")
        #expect(MomentComposer.durationText(60) == "1 h")
        #expect(MomentComposer.durationText(75) == "1 h 15 min")
    }
}
