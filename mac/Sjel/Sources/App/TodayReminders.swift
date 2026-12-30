import EventKit
import Foundation
import SjelKit

/// Open Apple Reminders that are due by the end of today, for Today's task card.
/// A reminder that was copied into the tasks shows there. Completing one here writes it in Reminders.
struct TodayReminder: Identifiable, Sendable, Equatable {
    let id: String
    /// The ID of the task that a copy of this reminder has.
    var copy = ""
    let title: String
    let list: String
    let due: Date?

    /// Overdue first, then by due time, then by title.
    static func rank(_ a: Self, _ b: Self) -> Bool {
        let lhs = a.due ?? .distantFuture
        let rhs = b.due ?? .distantFuture
        if lhs != rhs { return lhs < rhs }
        return a.title.localizedStandardCompare(b.title) == .orderedAscending
    }
}

enum TodayReminders {
    enum Access: Sendable, Equatable { case granted, notAsked, denied }

    enum Failure: LocalizedError {
        case missing
        var errorDescription: String? { "The reminder is gone from Reminders. Refresh Today." }
    }

    static var access: Access {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    /// Asks macOS once. Returns true when Sjel may read and complete reminders.
    static func requestAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToReminders()) ?? false
    }

    /// Incomplete reminders due before the end of `now`'s day. Nil without access.
    static func load(now: Date = .now, calendar: Calendar = .current) async -> [TodayReminder]? {
        guard access == .granted else { return nil }
        let store = EKEventStore()
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
        let reminders: [TodayReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { found in
                let rows = (found ?? []).map { reminder in
                    TodayReminder(
                        id: reminder.calendarItemIdentifier,
                        copy: ReminderImport.id(reminder.calendarItemExternalIdentifier ?? reminder.calendarItemIdentifier).uuidString.lowercased(),
                        title: reminder.title ?? "Untitled",
                        list: reminder.calendar?.title ?? "",
                        due: reminder.dueDateComponents.flatMap { calendar.date(from: $0) }
                    )
                }
                continuation.resume(returning: rows)
            }
        }
        return reminders.sorted(by: TodayReminder.rank)
    }

    /// Every open reminder, for the copy into the tasks. Nil without access.
    static func all(calendar: Calendar = .current) async -> [ReminderItem]? {
        guard access == .granted else { return nil }
        let store = EKEventStore()
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { found in
                continuation.resume(returning: (found ?? []).map { reminder in
                    let alarms = reminder.alarms ?? []
                    let due = reminder.dueDateComponents.flatMap { calendar.date(from: $0) }
                    return ReminderItem(id: reminder.calendarItemExternalIdentifier ?? reminder.calendarItemIdentifier, title: reminder.title ?? "", list: reminder.calendar?.title ?? "",
                                        notes: reminder.notes, url: reminder.url?.absoluteString, due: due, hasTime: reminder.dueDateComponents?.hour != nil,
                                        alert: alarms.lazy.compactMap { $0.absoluteDate ?? ($0.structuredLocation == nil ? due?.addingTimeInterval($0.relativeOffset) : nil) }.first,
                                        priority: reminder.priority, repeats: reminder.hasRecurrenceRules, hasPlace: alarms.contains { $0.structuredLocation != nil },
                                        isShared: reminder.calendar?.isSubscribed == true)
                })
            }
        }
    }

    /// Marks the reminder done or open in Reminders. Undo calls it with `false`.
    static func setCompleted(_ id: String, _ completed: Bool) throws {
        let store = EKEventStore()
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { throw Failure.missing }
        reminder.isCompleted = completed
        try store.save(reminder, commit: true)
    }
}
