import ActivityKit
import Foundation
import SoundscapeKit

/// Keeps one iOS Live Activity synchronized with Soundscape playback, Sleep Night, and Headphone Alarm.
@MainActor
final class SoundscapeLiveActivityManager {
    private var currentActivity: Activity<SoundscapeActivityAttributes>?
    private var lastState: SoundscapeActivityAttributes.ContentState?
    private var mutationTask: Task<Void, Never>?

    func sync(player: SoundscapePlayer, sleep: SleepCycleController) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let isSleepNight = sleep.phase != .idle && sleep.phase != .morning
        let shouldBeActive = player.isPlaying || player.wakeChimeActive || player.headphoneAlarmTargetDate != nil || isSleepNight

        guard shouldBeActive else {
            endAll()
            return
        }

        let now = Date()
        let sessionEndDate: Date? = (player.isPlaying && player.session.remainingSeconds != nil)
            ? now.addingTimeInterval(player.session.remainingSeconds ?? 0)
            : nil
        let sessionStartDate: Date? = (sessionEndDate != nil)
            ? now.addingTimeInterval(-player.session.elapsedSeconds)
            : nil
        let flowLabel: String? = player.flowCycle.isEnabled
            ? "Flow #\(player.flowCycle.completedFocusBlocks + 1) · \(player.flowCycle.isBreak ? "Break" : "Focus")"
            : nil

        let sleepWindowText: String? = if isSleepNight, let plan = sleep.plan {
            "\(plan.windowStart.formatted(date: .omitted, time: .shortened))–\(plan.windowEnd.formatted(date: .omitted, time: .shortened))"
        } else {
            nil
        }

        let recoveryText: String? = player.healthSummary.map { "\($0.recoveryState.rawValue) · \($0.recoveryScore)%" }
        let morningEventText: String? = if isSleepNight, let event = sleep.morningEvent {
            "First: \(event.title) \(event.start.formatted(date: .omitted, time: .shortened))"
        } else {
            nil
        }

        let state = SoundscapeActivityAttributes.ContentState(
            mode: player.mode,
            circadianPhase: isSleepNight ? sleepPhaseLabel(sleep) : player.circadianPhaseName,
            isPlaying: player.isPlaying || player.wakeChimeActive,
            sessionStartDate: sessionStartDate,
            sessionEndDate: sessionEndDate,
            flowLabel: flowLabel,
            headphoneAlarmTargetDate: player.headphoneAlarmTargetDate,
            sleepBedtime: isSleepNight ? (sleep.bedtime ?? now) : nil,
            sleepWakeTargetDate: isSleepNight ? sleep.plan?.target : nil,
            sleepWindowText: sleepWindowText,
            sleepTargetCycle: isSleepNight ? sleep.plan?.targetCycle : nil,
            bedLevelPercent: isSleepNight ? Int((sleep.nightLevel * 100).rounded()) : nil,
            recoveryText: recoveryText,
            morningEventText: morningEventText,
            isSleepNight: isSleepNight,
            isHeadphones: player.routeStatus.isHeadphones,
            outputName: player.routeStatus.outputName,
            pinnedModes: player.pinnedModes,
            title: player.soundTitle
        )

        if let last = lastState, !shouldUpdate(old: last, new: state) {
            return
        }
        lastState = state

        if let activity = currentActivity ?? Activity<SoundscapeActivityAttributes>.activities.first {
            currentActivity = activity
            let activityID = activity.id
            enqueueMutation {
                await Self.updateActivity(id: activityID, state: state)
            }
        } else {
            do {
                currentActivity = try Activity.request(
                    attributes: SoundscapeActivityAttributes(),
                    content: ActivityContent(state: state, staleDate: nil),
                    pushType: nil
                )
            } catch {
                // Ignore Live Activity request failures (e.g., background restrictions or Simulator limits).
            }
        }
    }

    private func endAll() {
        lastState = nil
        let existing = currentActivity.map { [$0] } ?? Activity<SoundscapeActivityAttributes>.activities
        let ids = Set(existing.map(\.id))
        currentActivity = nil
        guard !ids.isEmpty else { return }
        enqueueMutation {
            await Self.endActivities(ids: ids)
        }
    }

    private func enqueueMutation(_ work: @escaping @Sendable () async -> Void) {
        let previous = mutationTask
        mutationTask = Task.detached {
            await previous?.value
            await work()
        }
    }

    nonisolated private static func updateActivity(id: String, state: SoundscapeActivityAttributes.ContentState) async {
        guard let target = Activity<SoundscapeActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await target.update(ActivityContent(state: state, staleDate: nil))
    }

    nonisolated private static func endActivities(ids: Set<String>) async {
        for activity in Activity<SoundscapeActivityAttributes>.activities where ids.contains(activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func sleepPhaseLabel(_ sleep: SleepCycleController) -> String {
        switch sleep.phase {
        case .windDown:
            return "Winding down"
        case .asleep:
            if let plan = sleep.plan, let cycle = plan.targetCycle {
                return "Cycle \(cycle) target"
            }
            return "Smart alarm armed"
        case .waking:
            return sleep.wakeReason?.label ?? "Good morning"
        case .idle, .morning:
            return "Sleep"
        }
    }

    func shouldUpdate(
        old: SoundscapeActivityAttributes.ContentState,
        new: SoundscapeActivityAttributes.ContentState
    ) -> Bool {
        if old.modeRawValue != new.modeRawValue
            || old.modeTitle != new.modeTitle
            || old.isPlaying != new.isPlaying
            || old.circadianPhase != new.circadianPhase
            || old.flowLabel != new.flowLabel
            || old.isSleepNight != new.isSleepNight
            || old.isHeadphones != new.isHeadphones
            || old.headphoneAlarmTargetDate != new.headphoneAlarmTargetDate
            || old.sleepWakeTargetDate != new.sleepWakeTargetDate
            || old.sleepWindowText != new.sleepWindowText
            || old.sleepTargetCycle != new.sleepTargetCycle
            || old.bedLevelPercent != new.bedLevelPercent
            || old.recoveryText != new.recoveryText
            || old.morningEventText != new.morningEventText
            || old.pinnedModeRawValues != new.pinnedModeRawValues
            || (old.sessionEndDate == nil) != (new.sessionEndDate == nil) {
            return true
        }
        if let oldEnd = old.sessionEndDate, let newEnd = new.sessionEndDate {
            return abs(oldEnd.timeIntervalSince(newEnd)) > 2.0
        }
        return false
    }
}
