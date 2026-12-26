import Foundation
import SjelKit
import Testing
@testable import Sjel

struct TodayPrimaryActionTests {
    private static let calendar = Calendar.current
    private static let morning = calendar.startOfDay(for: .now).addingTimeInterval(9 * 3600)

    private static func choose(_ context: MomentContext, eventHasPlace: Bool = true, canImport: Bool = true) -> TodayPrimaryAction? {
        TodayPrimaryAction.choose(moments: MomentComposer.compose(context), eventHasPlace: eventHasPlace, canImport: canImport)
    }

    /// Every state that offers an action at once: departure, homelab, decisions, event, tasks and focus.
    private static var everything: MomentContext {
        MomentContext(
            now: morning, place: .atMac,
            decisions: .init(count: 2, headline: "Decide", urgent: true, firstID: "a"),
            nextEvent: .init(title: "Workshop", start: morning.addingTimeInterval(5 * 3600), detail: "Example Street"),
            nextDeparture: .init(title: "Alpha → Beta", start: morning.addingTimeInterval(40 * 60)),
            tasks: .init(open: 3, overdue: 1, top: "Form"),
            homelab: .init(nodesNeedingYou: 1, headline: "Node offline", critical: true)
        )
    }

    @Test static func theMostUrgentStateWins() {
        var context = everything
        #expect(choose(context) == .moment(.departure))
        context.nextDeparture = nil
        #expect(choose(context) == .moment(.homelab))
        context.homelab = nil
        #expect(choose(context) == .moment(.decisions))
        context.decisions = nil
        #expect(choose(context) == .moment(.event), "overdue tasks rank first but have no button")
    }

    @Test static func cardsWithoutAnActionPassItOn() {
        var context = everything
        (context.nextDeparture, context.homelab) = (nil, nil)
        context.decisions?.firstID = nil
        #expect(choose(context) == .moment(.event), "no first decision, so no walk-through button")
        #expect(choose(context, eventHasPlace: false) == .moment(.focus))
    }

    @Test static func financeIsTheLastResort() {
        // Something plays, so there is no focus card. The player is a quiet line.
        let calm = MomentContext(now: morning, place: .atMac, playing: "Focus")
        #expect(choose(calm) == .financeImport)
        #expect(choose(calm, canImport: false) == nil)
    }

    @Test static func adviceCountsOnlyWithAnActionForNow() {
        var context = MomentContext(now: morning, place: .atMac, playing: "Focus", rest: .init(lastNightHours: 5))
        #expect(choose(context, canImport: false) == nil, "the nap is still hours away")
        context.now = calendar.startOfDay(for: .now).addingTimeInterval(14 * 3600)
        #expect(choose(context) == .moment(.recovery))
    }
}
