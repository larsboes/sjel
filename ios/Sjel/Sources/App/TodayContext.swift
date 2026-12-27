import Foundation
import HomelabKit
import SjelKit
import SoundscapeKit

/// What Today and the widgets show, from the data in `AppServices`.
extension AppServices {
    /// What the homelab nodes answered to this iPhone. Nil before the first load.
    private var nodes: TodayBoard.Nodes? {
        let store = HomelabStore.shared
        guard store.loadedAt != nil else { return nil }
        return TodayBoard.Nodes(names: store.reports.map(\.node.name), answered: store.reports.count { $0.status != nil }, attention: store.attention.map {
            MomentContext.Homelab(nodesNeedingYou: $0.nodesNeedingYou, headline: $0.headline, critical: $0.critical)
        })
    }

    /// The booked legs for Today. A test can bring its own.
    private var todayLegs: [BookedLeg] {
        #if DEBUG
        TodayFixture.current?.legs ?? trips.booked
        #else
        trips.booked
        #endif
    }

    private func journeys(_ legs: [BookedLeg]) -> [TodayBoard.Journey] {
        legs.map {
            TodayBoard.Journey(trip: $0.tripName, code: $0.code, origin: $0.origin, destination: $0.destination, departs: $0.departs,
                               arrives: $0.id == tripTracker.tracked?.leg?.id ? $0.arrival(live: tripTracker.status) : $0.arrives)
        }
    }

    /// Everything that Today shows.
    func board(at now: Date) -> TodayBoard {
        TodayBoard(context: context(at: now), journeys: journeys(todayLegs), events: deviceEvents, knowsTrips: knowsTrips, feed: answers.applied(to: ticks.applied(to: today.feed)), problem: today.problem, hasServer: today.hasServer, isStarting: today.isStarting, nodes: nodes)
    }

    /// The phone's own facts. Playback is left out here: Today's sound tile shows it. `TodayBoard` adds the homelab's.
    private func context(at now: Date) -> MomentContext {
        let leg = todayLegs.first { $0.departs > now }
        let live = tripTracker.status
        let current = todayLegs.underWay(live: live, now: now)
        return MomentContext(
            now: now,
            place: .away,
            nextDeparture: leg.map {
                MomentContext.Timed(title: "\($0.origin) → \($0.destination)", start: $0.departs, detail: $0.code)
            },
            leaveBy: leaveBy,
            tripUnderWay: current.map {
                MomentContext.Trip(title: "\($0.origin) → \($0.destination)", arrives: $0.arrival(live: live),
                                   detail: [$0.code, $0.coachSeat].compactMap(\.self).joined(separator: " · "))
            },
            rest: RestSummary.make(history: sleep.history, health: soundscape.healthSummary, now: now).map {
                MomentContext.Rest(lastNightHours: $0.lastNightHours, weekAverageHours: $0.weekAverageHours,
                                   previousWeekAverageHours: $0.previousWeekAverageHours, freshWakes: $0.freshWakes,
                                   groggyWakes: $0.groggyWakes, readyMinutes: sleep.readyMinutes)
            },
            // Without any answer the connection is the likely problem, not a node.
            homelab: nodes.flatMap { $0.answered > 0 ? $0.attention : nil },
            preferences: preferences.value
        )
    }

    func publishWidgetSnapshots() {
        let now = Date()
        let moments = MomentComposer.compose(context(at: now))
        let todayItems = moments.prefix(5).map { moment in
            SjelTodaySnapshot.Item(
                id: String(describing: moment.id),
                title: moment.title,
                detail: moment.detail,
                symbol: moment.kind.symbol,
                routeURL: moment.route?.url.absoluteString,
                isLead: moment.prominence == .lead
            )
        }
        let todaySnap = SjelTodaySnapshot(updatedAt: now, items: todayItems)

        let rest = RestSummary.make(history: sleep.history, health: soundscape.healthSummary, now: now)
        let recentHours = sleep.history.suffix(7).compactMap { record -> Double? in
            let end = record.wake ?? record.stoppedAt
            let start = record.onset ?? record.bedtime
            let hours = end.timeIntervalSince(start) / 3600.0
            return hours > 0.5 && hours < 16 ? hours : nil
        }
        let sleepSnap = SjelSleepSnapshot(
            updatedAt: now,
            lastNightHours: rest?.lastNightHours,
            weekAverageHours: rest?.weekAverageHours,
            recoveryScore: soundscape.healthSummary?.recoveryScore,
            recoveryState: soundscape.healthSummary?.recoveryState.rawValue,
            circadianPhase: soundscape.circadianPhaseName,
            isNightActive: sleep.phase != .idle,
            wakeTarget: sleep.plan?.target,
            recentNightHours: recentHours,
            insight: soundscape.healthSummary?.adaptiveInsight
        )

        let tripSnap = trips.snapshot(live: tripTracker.status, now: now)
        let nowInput = NowInput(journeys: journeys(trips.booked), knowsTrips: knowsTrips, rest: context(at: now).rest,
                                restDay: Calendar.current.startOfDay(for: now), preferences: preferences.value)

        Task.detached(priority: .utility) {
            todaySnap.save()
            nowInput.save()
            sleepSnap.save()
            tripSnap.save()
        }
    }
}
