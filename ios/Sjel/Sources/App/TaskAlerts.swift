import BackgroundTasks
import SjelKit
import UIKit
import UserNotifications

/// Rings for a task at its time, with **Done** and **Tomorrow** in the alert. The tasks are the source: each load plans all alerts again.
@MainActor
final class TaskAlerts {
    nonisolated static let refreshID = "io.github.larsboes.sjel.tasks"
    private nonisolated static let category = "sjel.task", prefix = "sjel.task."
    private enum Action { static let done = "sjel.task.done", tomorrow = "sjel.task.tomorrow" }
    private var planned: [TaskAlert]?

    /// Plans again whenever the list changes.
    func follow(_ book: RecordBook) {
        guard book.changed == nil, !ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        book.changed = { [weak self] records in
            let next = TaskAlert.plan(records, now: .now)
            guard let self, next != planned else { return }
            planned = next
            Task { await Self.schedule(next, asks: true) }
        }
    }

    static func register() {
        let done = UNNotificationAction(identifier: Action.done, title: "Done", icon: UNNotificationActionIcon(systemImageName: "checkmark"))
        let tomorrow = UNNotificationAction(identifier: Action.tomorrow, title: "Tomorrow", icon: UNNotificationActionIcon(systemImageName: "sunrise"))
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: category, actions: [done, tomorrow], intentIdentifiers: [])])
    }

    nonisolated static func isOne(_ request: UNNotificationRequest) -> Bool { request.identifier.hasPrefix(prefix) }

    /// - Parameter asks: may ask for the permission, which happens with the first task that has a time.
    static func schedule(_ alerts: [TaskAlert], asks: Bool) async {
        let center = UNUserNotificationCenter.current()
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        if !alerts.isEmpty {
            let status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined, !asks { return }
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        }
        center.removePendingNotificationRequests(withIdentifiers: Array(Set(old).subtracting(alerts.map { prefix + $0.id })))
        for alert in alerts {
            let content = UNMutableNotificationContent()
            (content.title, content.body, content.sound, content.categoryIdentifier, content.interruptionLevel) = (alert.title, alert.detail, .default, category, .timeSensitive)
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: alert.at)
            // The same identifier replaces the older alert of the task.
            try? await center.add(UNNotificationRequest(identifier: prefix + alert.id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }

    /// Done and Tomorrow work without opening the app. A tap on the alert opens the task.
    static func answer(_ request: String, action: String) async {
        let id = String(request.dropFirst(prefix.count))
        guard [Action.done, Action.tomorrow].contains(action) else {
            if action == UNNotificationDefaultActionIdentifier { await UIApplication.shared.open(SjelRoute.task(id).url) }
            return
        }
        let book = RecordBook(.tasks, store: Vault.records)
        await book.open()
        guard let task = book.record(id).flatMap({ PlanTask($0) }), task.state.isActive else { return }
        if action == Action.done { await book.move(task, to: .done) } else {
            await book.postpone(task, to: Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now))!)
        }
        await schedule(TaskAlert.plan(book.records, now: .now), asks: false)
    }

    // MARK: Without the app open

    static func askForBackgroundTime() {
        guard !ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = .now + 2 * 3600
        try? BGTaskScheduler.shared.submit(request)
    }

    static func refresh() async {
        askForBackgroundTime()
        guard let store = Vault.records, (try? await store.refresh(.tasks)) != nil, let records = try? await store.records(.tasks) else { return }
        await schedule(TaskAlert.plan(records, now: .now), asks: false)
    }
}
