import Foundation
import Testing
@testable import SjelKit

/// The day after a short night, focus in calendar gaps, the early-start eve and the weekly card.
/// 2026-12-15 is a Tuesday; `MomentComposerTests.at` builds times on it in Berlin.
@Suite struct AdaptiveMomentTests {
    typealias T = MomentComposerTests

    static func context(at now: Date, rest: MomentContext.Rest? = nil) -> MomentContext {
        MomentContext(now: now, calendar: T.calendar, place: .atMac, rest: rest)
    }

    @Test func shortNightOffersNapSlotThenNapNowAndAnEarlierWindDown() {
        let rest = MomentContext.Rest(lastNightHours: 5.3, weekAverageHours: 7.4)
        let morning = MomentComposer.compose(Self.context(at: T.at(9), rest: rest))
        let card = morning.first { $0.kind == .recovery }
        #expect(card?.title == "Short night: 5 h 18 min")
        #expect(card?.detail == "Power nap 13:30–13:55 · wind down at 20:00")
        #expect(card?.action == nil)
        #expect(morning.first { $0.kind == .focus }?.minutes == MomentComposer.shortFocusMinutes)

        let afterLunch = MomentComposer.compose(Self.context(at: T.at(14), rest: rest)).first { $0.kind == .recovery }
        #expect(afterLunch?.action == Moment.Action(title: "Power nap", route: .sleep))

        let evening = MomentComposer.compose(Self.context(at: T.at(20, 5), rest: rest))
        #expect(evening.first { $0.kind == .windDown }?.detail == "After a short night, sleep early")
        #expect(!evening.contains { $0.kind == .recovery })
    }

    @Test func normalNightKeepsTheUsualDay() {
        let rest = MomentContext.Rest(lastNightHours: 7.6, weekAverageHours: 7.5)
        let day = MomentComposer.compose(Self.context(at: T.at(9), rest: rest))
        #expect(!day.contains { $0.kind == .recovery })
        #expect(day.first { $0.kind == .focus }?.minutes == MomentComposer.longFocusMinutes)
        #expect(!MomentComposer.compose(Self.context(at: T.at(20, 30), rest: rest)).contains { $0.kind == .windDown })
        #expect(MomentComposer.compose(Self.context(at: T.at(21), rest: rest)).contains { $0.kind == .windDown })
    }

    @Test func sleepDebtMovesWindDownHalfAnHour() {
        let rest = MomentContext.Rest(lastNightHours: 7.0, weekAverageHours: 6.2)
        let moments = MomentComposer.compose(Self.context(at: T.at(20, 35), rest: rest))
        #expect(moments.first { $0.kind == .windDown }?.detail == "Short nights this week")
    }

    @Test func focusFitsTheCalendarGap() {
        var context = Self.context(at: T.at(13), rest: .init(lastNightHours: 7.5))
        context.nextEvent = .init(title: "Team sync", start: T.at(15))
        let focus = MomentComposer.compose(context).first { $0.kind == .focus }
        #expect(focus?.title == "Focus until 14:50")
        #expect(focus?.detail == "Free until Team sync · 2 × 50 min")

        context.nextEvent = .init(title: "Team sync", start: T.at(13, 30))
        #expect(!MomentComposer.compose(context).contains { $0.kind == .focus }, "20 free minutes are too few")

        context.nextEvent = .init(title: "Team sync", start: T.at(13, 45))
        #expect(MomentComposer.compose(context).first { $0.kind == .focus }?.detail == "Free until Team sync · 35 min")
    }

    @Test func earlyDepartureEvePlansWakeAndBedWithoutArming() {
        var context = Self.context(at: T.at(19), rest: .init(lastNightHours: 7.5, readyMinutes: 45))
        let train = T.at(6, 12).addingTimeInterval(86_400)
        context.nextDeparture = .init(title: "ICE 572", start: train)
        let moments = MomentComposer.compose(context)
        let early = moments.first { $0.kind == .earlyStart }
        #expect(early?.title == "Early start: ICE 572 at 06:12")
        #expect(early?.detail == "Wake by 05:27 · in bed by 21:57 · plan Critical Wake")
        #expect(early?.route == .sleep)
        #expect(!moments.contains { $0.kind == .departure }, "One card for the train")
        // Bed by 21:57: the wind-down starts 30 minutes earlier, at 21:27.
        context.now = T.at(21, 30)
        #expect(MomentComposer.compose(context).first { $0.kind == .windDown }?.detail == "Early start tomorrow")

        context.now = T.at(15)
        #expect(!MomentComposer.compose(context).contains { $0.kind == .earlyStart }, "Only in the evening")
        context.now = T.at(19)
        context.nextDeparture = .init(title: "ICE 572", start: T.at(10).addingTimeInterval(86_400))
        #expect(!MomentComposer.compose(context).contains { $0.kind == .earlyStart }, "10:00 is not early")
    }

    @Test func weekCardOnSundayEveningAndMondayMorningOnly() {
        let rest = MomentContext.Rest(lastNightHours: 7, weekAverageHours: 6.5, previousWeekAverageHours: 6.9,
                                      freshWakes: 3, groggyWakes: 2)
        let sunday = T.at(18).addingTimeInterval(5 * 86_400)
        let card = MomentComposer.compose(Self.context(at: sunday, rest: rest)).first { $0.kind == .week }
        #expect(card?.title == "This week: 6 h 30 min a night")
        #expect(card?.detail == "24 min less than last week · 3 fresh, 2 groggy · Try: wind down 30 min earlier")
        let monday = T.at(9).addingTimeInterval(6 * 86_400)
        #expect(MomentComposer.compose(Self.context(at: monday, rest: rest)).contains { $0.kind == .week })
        #expect(!MomentComposer.compose(Self.context(at: T.at(18), rest: rest)).contains { $0.kind == .week })
    }

    @Test func noRestDataChangesNothing() {
        let moments = MomentComposer.compose(Self.context(at: T.at(9)))
        #expect(moments.map(\.kind) == [.focus])
        #expect(moments.first?.minutes == MomentComposer.shortFocusMinutes)
    }
}
