import Foundation
import SjelKit
import SoundscapeKit
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Pure scheduling rules for widget relevance windows, kept free of UI and storage so they're testable.
enum RelevanceCuePlanner {
    /// Surface the widget this long before a booked leg departs.
    static let transitLeadTime: TimeInterval = 45 * 60
    /// Keep the bedtime cue up briefly after the planned bedtime.
    static let bedtimeTrailing: TimeInterval = 30 * 60
    /// Ignore events further out than this; the app replans on the next refresh.
    static let horizon: TimeInterval = 36 * 60 * 60

    /// - Parameters:
    ///   - trips: booked legs as departure–arrival intervals.
    ///   - bedtime: the planned bedtime, if any.
    ///   - windDownMinutes: how long before `bedtime` the wind-down window opens.
    ///   - flowBlockEnd: the end of the active Flow focus block, or `nil` when Flow isn't running.
    static func planCues(
        now: Date,
        trips: [DateInterval],
        bedtime: Date?,
        windDownMinutes: Int,
        flowBlockEnd: Date?
    ) -> [RelevanceCue] {
        let limit = now.addingTimeInterval(horizon)
        var cues: [RelevanceCue] = []

        for leg in trips where leg.end > now {
            let start = leg.start.addingTimeInterval(-transitLeadTime)
            guard start < limit else { continue }
            cues.append(RelevanceCue(kind: .transitLeg, start: start, end: leg.end))
        }

        if let bedtime {
            let start = bedtime.addingTimeInterval(-Double(max(0, windDownMinutes)) * 60)
            let end = bedtime.addingTimeInterval(bedtimeTrailing)
            if end > now, start < limit {
                cues.append(RelevanceCue(kind: .bedtime, start: start, end: end))
            }
        }

        if let flowBlockEnd, flowBlockEnd > now {
            cues.append(RelevanceCue(kind: .flowBlock, start: now, end: flowBlockEnd))
        }

        return cues.sorted { $0.start < $1.start }
    }
}

/// Saves relevance cues for the widget extension and asks WidgetKit to re-read them.
@MainActor
enum RelevanceDonations {
    /// A Flow block without a session timer is assumed to run one standard focus block.
    private static let defaultFlowBlock: TimeInterval = 25 * 60

    static func quantizeToMinute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded() * 60)
    }

    static func refresh(
        legs: [BookedLeg],
        sleep: SleepCycleController,
        player: SoundscapePlayer,
        now: Date = Date()
    ) {
        let quantizedNow = Date(timeIntervalSinceReferenceDate: floor(now.timeIntervalSinceReferenceDate / 60) * 60)
        let flowBlockEnd: Date? = if player.isPlaying, player.flowCycle.isEnabled, !player.flowCycle.isBreak {
            quantizeToMinute(player.sessionEndDate ?? now.addingTimeInterval(player.session.remainingSeconds ?? defaultFlowBlock))
        } else {
            nil
        }
        let isSleepNight = sleep.phase != .idle && sleep.phase != .morning
        var cues = RelevanceCuePlanner.planCues(
            now: quantizedNow,
            trips: legs.filter { $0.arrives > $0.departs }.map { DateInterval(start: $0.departs, end: $0.arrives) },
            bedtime: isSleepNight ? nil : sleep.bedtimes(now: quantizedNow).first?.bedtime,
            windDownMinutes: sleep.windDownMinutes,
            flowBlockEnd: flowBlockEnd
        )
        // Preserve the original start timestamp of an unchanged Flow cue so scene changes don't rewrite disk.
        let existing = RelevanceCue.store.load()
        if let existingFlow = existing.first(where: { $0.kind == .flowBlock }),
           let idx = cues.firstIndex(where: { $0.kind == .flowBlock && $0.end == existingFlow.end }),
           existingFlow.start <= now {
            cues[idx] = RelevanceCue(kind: .flowBlock, start: existingFlow.start, end: existingFlow.end)
            cues.sort { $0.start < $1.start }
        }
        save(cues, existing: existing)
    }

    /// Updates only transit cues (preserving any saved bedtime or Flow cues), e.g. right after importing a ticket.
    static func refreshTrips(_ legs: [BookedLeg], now: Date = Date()) {
        let tripCues = RelevanceCuePlanner.planCues(
            now: now,
            trips: legs.filter { $0.arrives > $0.departs }.map { DateInterval(start: $0.departs, end: $0.arrives) },
            bedtime: nil,
            windDownMinutes: 0,
            flowBlockEnd: nil
        )
        let existing = RelevanceCue.store.load()
        let kept = existing.filter { $0.kind != .transitLeg && $0.end > now }
        save((kept + tripCues).sorted { $0.start < $1.start }, existing: existing)
    }

    private static func save(_ cues: [RelevanceCue], existing: [RelevanceCue]? = nil) {
        let current = existing ?? RelevanceCue.store.load()
        guard cues != current else { return }
        _ = try? RelevanceCue.store.update { $0 = cues }
        #if canImport(WidgetKit)
        for kind in RelevanceCue.widgetKinds {
            WidgetCenter.shared.invalidateRelevance(ofKind: kind)
        }
        #endif
    }
}
