import ActivityKit
import Foundation
import SjelKit

/// The trip that Sjel follows: one booked leg or one searched route. The app shell holds it, and it is saved, so a
/// relaunch goes on with the same trip and its Live Activity.
@MainActor @Observable
final class TripTracker {
    struct Tracked: Codable, Equatable {
        /// Nil for a searched route.
        var leg: BookedLeg?
        var route: ScoredTransitRoute
        var origin: String
        var destination: String
        var startedAt: Date
    }

    private static let storageName = "sjel.transit.tracked"
    /// A forgotten trip stops this long after its planned arrival.
    static let graceAfterArrival: TimeInterval = 4 * 3600

    private(set) var tracked: Tracked? { didSet { save() } }
    /// Live data of the booked leg. Not saved, because it is old after a relaunch.
    private(set) var status: BookedLegLiveStatus?
    /// When the live source answered last for the followed leg.
    @ObservationIgnored private var answeredAt: Date?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let activity: any TripActivity
    @ObservationIgnored private let arrivals: ArrivalStore
    @ObservationIgnored private let liveStatus: (BookedLeg) async -> BookedLegLiveStatus

    init(defaults: UserDefaults = .standard, activity: any TripActivity = TripLiveActivity(), arrivals: ArrivalStore = .phone, now: Date = Date(),
         liveStatus: @escaping (BookedLeg) async -> BookedLegLiveStatus = { await $0.liveStatus() }) {
        self.defaults = defaults
        self.activity = activity
        self.arrivals = arrivals
        self.liveStatus = liveStatus
        guard let data = defaults.data(forKey: Self.storageName),
              let saved = try? JSONDecoder().decode(Tracked.self, from: data) else { return }
        // Arrived on the Lock Screen, or a dismissal, ended the activity while Sjel was closed.
        guard !Self.isOver(saved, now: now), !activity.isEnabled || activity.isRunning else {
            defaults.removeObject(forKey: Self.storageName)
            return
        }
        tracked = saved
    }

    private static func isOver(_ trip: Tracked, now: Date) -> Bool {
        let arrival = trip.leg?.arrives ?? trip.route.arrival ?? trip.startedAt
        return now > arrival.addingTimeInterval(graceAfterArrival)
    }

    func isTracking(_ leg: BookedLeg) -> Bool { tracked?.leg?.id == leg.id }

    /// Takes the new times when the plan of the tracked leg changed.
    func follow(_ legs: [BookedLeg]) async {
        guard let old = tracked?.leg, let new = legs.first(where: isTracking), new != old else { return }
        tracked?.leg = new
        if new.departs != old.departs { status = nil }
        await refreshLeg()
    }

    // MARK: - Start, refresh, end

    func track(_ leg: BookedLeg) async {
        if !isTracking(leg) {
            status = nil
            answeredAt = nil
            tracked = Tracked(leg: leg, route: Self.route(for: leg, live: nil), origin: leg.origin,
                              destination: leg.destination, startedAt: Date())
        }
        await refreshLeg()
    }

    func track(_ route: ScoredTransitRoute, from origin: String, to destination: String) async {
        status = nil
        tracked = Tracked(leg: nil, route: route, origin: origin, destination: destination, startedAt: Date())
        let hint = route.transferConfidencePct < 50
            ? "Low transfer confidence (\(route.transferConfidencePct)%). Check a rail-only route." : nil
        await show(route, hint: hint)
    }

    /// The best route of a new search replaces the followed one. The start time stays.
    func replaceRoute(_ route: ScoredTransitRoute) async {
        guard tracked != nil, tracked?.leg == nil else { return }
        tracked?.route = route
        await show(route, hint: route.transferConfidencePct < 50 ? "Switch to \(route.legsSummary) (\(route.p90Min) min)" : nil)
    }

    func end() async {
        tracked = nil
        status = nil
        await activity.end()
    }

    /// Ends the trip and records the arrival: a booked leg in its trip note, a leg from the homelab on this iPhone,
    /// a route as its delay against the plan. The trip goes on when the arrival cannot be saved.
    func arrive(vault: Vault, now: Date = Date()) async throws -> String {
        guard let tracked else { return "" }
        let summary: String
        if let leg = tracked.leg, leg.noteRelativePath == nil {
            try arrivals.append(ArrivalStore.Arrival(leg, status: status, arrivedAt: now))
            let delay = Int((now.timeIntervalSince(leg.arrives) / 60).rounded())
            summary = "Saved on this iPhone: \(leg.code) arrived \(TripTime(ends: now, endZone: leg.arrivesZone).endText() ?? ""), \(delay >= 0 ? "+" : "")\(delay) min"
        } else if let leg = tracked.leg {
            let line = VaultTripStore.liveLogLine(leg: leg, arrivedAt: now, status: status)
            try VaultTripStore.appendLiveLog(vault: vault, leg: leg, line: line)
            summary = "Logged to \(leg.tripName): \(line.dropFirst(2))"
        } else {
            let actual = max(1, Int((now.timeIntervalSince(tracked.startedAt) / 60).rounded()))
            let overruns = "sjel.transit.overruns"
            let history = ((defaults.array(forKey: overruns) as? [Int]) ?? []) + [max(0, actual - tracked.route.scheduledMin)]
            defaults.set(Array(history.suffix(100)), forKey: overruns)
            summary = "Arrived after \(actual) min, planned \(tracked.route.scheduledMin) min"
        }
        await end()
        return summary
    }

    /// Keeps a booked leg and its Live Activity current while Sjel runs.
    func keepCurrent() async {
        while !Task.isCancelled, let trip = tracked, let leg = trip.leg {
            if Self.isOver(trip, now: Date()) { return await end() }
            await refreshLeg()
            let wasRunning = activity.isRunning
            try? await Task.sleep(for: leg.mode == .flight ? .seconds(300) : .seconds(60))
            guard !Task.isCancelled, isTracking(leg) else { return }
            // The Arrived button or a dismissal ended the activity: stop, do not request a new one.
            if wasRunning && !activity.isRunning { return await end() }
        }
    }

    private func refreshLeg() async {
        guard let leg = tracked?.leg else { return }
        let fresh = await liveStatus(leg)
        // The trip can end or change while the request runs.
        guard isTracking(leg) else { return }
        if fresh.isLive { answeredAt = Date() }
        let live = fresh.keeping(status, of: leg)
        status = live
        let route = Self.route(for: leg, live: live)
        tracked?.route = route
        await activity.show(
            TransitTripAttributes(origin: leg.origin, destination: leg.destination, legsSummary: leg.code, mode: leg.mode.rawValue),
            state: TransitTripAttributes.ContentState(
                currentLeg: leg.code,
                nextTransfer: nil,
                transferConfidencePct: route.transferConfidencePct,
                p90Arrival: route.p90Arrival,
                delayMin: live.delayMin,
                bailoutHint: live.otherTrainHint,
                platform: live.platform,
                platformChanged: live.platformChanged,
                expectedArrival: live.expectedArrival ?? leg.arrives,
                note: live.cancelled ? "Cancelled" : live.note,
                answeredAt: answeredAt
            ))
    }

    private func show(_ route: ScoredTransitRoute, hint: String?) async {
        guard let tracked else { return }
        await activity.show(
            TransitTripAttributes(origin: tracked.origin, destination: tracked.destination, legsSummary: route.legsSummary),
            state: TransitTripAttributes.ContentState(
                currentLeg: route.legs.first { !$0.walking }?.lineName ?? route.legsSummary,
                nextTransfer: route.weakestTransfer,
                transferConfidencePct: route.transferConfidencePct,
                p90Arrival: route.p90Arrival,
                delayMin: route.legs.map(\.arrivalDelayMin).max() ?? 0,
                bailoutHint: hint
            ))
    }

    private func save() {
        guard let tracked else { return defaults.removeObject(forKey: Self.storageName) }
        defaults.set(try? JSONEncoder().encode(tracked), forKey: Self.storageName)
    }

    // MARK: - Text and values of a booked leg

    static func statusLine(leg: BookedLeg, live: BookedLegLiveStatus?) -> String {
        guard let live else { return "Loading live data…" }
        guard live.isLive else {
            return leg.mode == .flight && !BoardingPassStore.hasPass(for: leg)
                ? "Schedule only. Import the boarding pass for live gate and delay."
                : "Schedule only. No live data right now."
        }
        var parts = [live.cancelled ? "Cancelled" : live.delayMin > 0 ? "+\(live.delayMin) min" : "On time"]
        if let platform = live.platform { parts.append("\(leg.mode.platformLabel) \(platform)") }
        if let note = live.note { parts.append(note) }
        return parts.joined(separator: " · ")
    }

    private static func route(for leg: BookedLeg, live: BookedLegLiveStatus?) -> ScoredTransitRoute {
        let delay = live?.delayMin ?? 0, cancelled = live?.cancelled ?? false, lifted = live?.zugbindungLifted ?? false
        let p90 = leg.arrives.addingTimeInterval(Double(max(delay, 6)) * 60)
        let minutes = max(1, Int((leg.arrives.timeIntervalSince(leg.departs) / 60).rounded()))
        return ScoredTransitRoute(
            id: leg.id,
            status: cancelled ? .avoid : (lifted ? .risky : .recommended),
            departure: leg.departs,
            arrival: leg.arrives,
            p90Arrival: p90,
            p95Arrival: p90.addingTimeInterval(5 * 60),
            legs: [TransitLeg(id: leg.id, origin: leg.origin, destination: leg.destination, departure: leg.departs,
                              arrival: leg.arrives, lineName: leg.code, product: "nationalExpress", walking: false,
                              cancelled: cancelled, departureDelayMin: delay, arrivalDelayMin: delay)],
            legsSummary: leg.code,
            scheduledMin: minutes,
            p90Min: minutes + max(delay, 6),
            p95Min: minutes + max(delay, 10),
            transferConfidencePct: cancelled ? 0 : (lifted ? 40 : 92),
            exclusiveTrack: true,
            meetsDeadline: nil,
            weakestTransfer: nil,
            reasons: []
        )
    }
}

/// The Live Activity of a trip. Tests replace it.
@MainActor protocol TripActivity {
    var isEnabled: Bool { get }
    var isRunning: Bool { get }
    func show(_ attributes: TransitTripAttributes, state: TransitTripAttributes.ContentState) async
    func end() async
}

struct TripLiveActivity: TripActivity {
    var isEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    var isRunning: Bool {
        Activity<TransitTripAttributes>.activities.contains { $0.activityState == .active || $0.activityState == .stale }
    }

    func show(_ attributes: TransitTripAttributes, state: TransitTripAttributes.ContentState) async {
        guard isEnabled else { return }
        await Self.upsert(attributes, state: state)
    }

    func end() async { await Self.endAll() }

    private nonisolated static func upsert(_ attributes: TransitTripAttributes, state: TransitTripAttributes.ContentState) async {
        // The views then dim the live values. Without this date they would look current while Sjel is closed.
        let content = ActivityContent(state: state, staleDate: (state.answeredAt ?? Date()).addingTimeInterval(20 * 60))
        // The attributes of an activity cannot change, so an activity for another trip ends first.
        var matched: Activity<TransitTripAttributes>?
        for activity in Activity<TransitTripAttributes>.activities {
            if matched == nil, activity.attributes.origin == attributes.origin,
               activity.attributes.destination == attributes.destination,
               activity.attributes.legsSummary == attributes.legsSummary {
                matched = activity
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        if let matched {
            await matched.update(content)
        } else {
            _ = try? Activity<TransitTripAttributes>.request(attributes: attributes, content: content, pushType: nil)
        }
    }

    private nonisolated static func endAll() async {
        for activity in Activity<TransitTripAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
