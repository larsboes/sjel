import AlarmKit
import SoundscapeKit
import SwiftUI

/// Schedules the iPhone system alarms independently of Sjel's audio session.
@MainActor
final class AlarmKitBackup: SleepBackupAlarm {
    private struct Metadata: AlarmMetadata {}

    private enum ScheduleError: LocalizedError {
        case notAuthorized

        var errorDescription: String? { "Allow Sjel to set alarms in iPhone Settings." }
    }

    private let defaults = UserDefaults.standard
    private static let idsKey = "soundscape.night.backup-alarm-ids"
    private static let legacyIDKeys = ["soundscape.night.backup-alarm-id", "soundscape.night.backup-alarm-followup-id"]

    private var knownIDs: [UUID] {
        let current = defaults.stringArray(forKey: Self.idsKey) ?? []
        let legacy = Self.legacyIDKeys.compactMap { defaults.string(forKey: $0) }
        return (current + legacy).compactMap(UUID.init(uuidString:))
    }

    func schedule(_ schedule: SleepBackupSchedule) async throws {
        let manager = AlarmManager.shared
        if manager.authorizationState != .authorized {
            guard try await manager.requestAuthorization() == .authorized else { throw ScheduleError.notAuthorized }
        }

        let previous = knownIDs
        let first = UUID()
        let followUp = schedule.followUp.map { _ in UUID() }
        let newIDs = [first] + [followUp].compactMap { $0 }
        // Record candidate IDs before scheduling so the next launch can still cancel them.
        remember(previous + newIDs)
        do {
            try await scheduleAlarm(id: first, at: schedule.first, title: "Time to get up")
            if let date = schedule.followUp, let followUp {
                try await scheduleAlarm(id: followUp, at: date, title: "Wake up · backup alarm")
            }
        } catch {
            remember(previous + cancel(newIDs, manager: manager))
            throw error
        }
        // Never create a gap between removing old alarms and confirming their replacements.
        remember(newIDs + cancel(previous, manager: manager))
    }

    func cancel() async {
        remember(cancel(knownIDs, manager: .shared))
    }

    private func remember(_ ids: [UUID]) {
        defaults.set(ids.map(\.uuidString), forKey: Self.idsKey)
        for key in Self.legacyIDKeys { defaults.removeObject(forKey: key) }
    }

    private func cancel(_ ids: [UUID], manager: AlarmManager) -> [UUID] {
        let scheduled = try? Set(manager.alarms.map(\.id))
        return ids.filter { id in
            if scheduled?.contains(id) == false { return false }
            do { try manager.cancel(id: id); return false }
            catch { return true }
        }
    }

    private func scheduleAlarm(id: UUID, at date: Date, title: LocalizedStringResource) async throws {
        let manager = AlarmManager.shared
        let attributes = AlarmAttributes<Metadata>(
            presentation: AlarmPresentation(alert: .init(title: title)),
            tintColor: Color(red: 1.0, green: 0.66, blue: 0.38)
        )
        _ = try await manager.schedule(id: id, configuration: .alarm(schedule: .fixed(date), attributes: attributes))
    }
}
