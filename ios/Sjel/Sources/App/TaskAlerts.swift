import BackgroundTasks
import CoreLocation
import SjelKit
import UIKit
import UserNotifications

/// Alerts for a task at its time and on arriving at its place, with **Done** and **Tomorrow**. The tasks are the source: each load plans all alerts again.
/// iOS watches the places itself, so the app needs Location only while it is in use.
@MainActor
final class TaskAlerts {
    nonisolated static let refreshID = "io.github.larsboes.sjel.tasks"
    private nonisolated static let category = "sjel.task", prefix = "sjel.task.", atPlace = ".place"
    private enum Action { static let done = "sjel.task.done", tomorrow = "sjel.task.tomorrow" }
    private static let location = CLLocationManager()
    private var planned: Plan?
    private var planning: Task<Void, Never>?
    private var saidWhy = false

    struct Plan: Equatable {
        var times: [TaskAlert] = [], places: [TaskPlaceAlert] = []
        var isEmpty: Bool { times.isEmpty && places.isEmpty }

        /// Reads the places only when a task names one, and asks the homelab when this iPhone does not know it yet.
        static func of(_ tasks: [SharedRecord], store: RecordStore?) async -> Plan {
            var plan = Plan(times: TaskAlert.plan(tasks, now: .now))
            let named = Set(tasks.compactMap { PlanTask($0) }.filter(\.state.isActive).compactMap(\.remindPlace))
            guard let store, !named.isEmpty else { return plan }
            var places = (try? await store.records(.places)) ?? []
            if !named.isSubset(of: places.map(\.id)), (try? await store.refresh(.places)) != nil { places = (try? await store.records(.places)) ?? places }
            plan.places = TaskPlaceAlert.plan(tasks, places: places, now: .now)
            return plan
        }
    }

    private static var seesPlaces: Bool { [.authorizedWhenInUse, .authorizedAlways].contains(location.authorizationStatus) }

    /// Plans again whenever the list changes.
    func follow(_ book: RecordBook) {
        guard book.changed == nil, !ProcessInfo.processInfo.arguments.contains("--ui-testing") else { return }
        book.changed = { [weak self, weak book] records in
            guard let self else { return }
            let before = planning
            // One after another, so an older plan never adds its alerts last.
            planning = Task {
                await before?.value
                let next = await Plan.of(records, store: Vault.records)
                guard next != self.planned else { return }
                self.planned = next
                await Self.schedule(next, asks: true)
                guard !next.places.isEmpty, !Self.seesPlaces else { return }
                // The owner can allow it later, and the next load plans the places again.
                self.planned = nil
                guard Self.location.authorizationStatus != .notDetermined, !self.saidWhy, let book, book.last == nil else { return }
                self.saidWhy = true
                book.fail("A task alerts at a place. Allow Location for Sjel in the iPhone settings.")
            }
        }
    }

    static func register() {
        let done = UNNotificationAction(identifier: Action.done, title: "Done", icon: UNNotificationActionIcon(systemImageName: "checkmark"))
        let tomorrow = UNNotificationAction(identifier: Action.tomorrow, title: "Tomorrow", icon: UNNotificationActionIcon(systemImageName: "sunrise"))
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: category, actions: [done, tomorrow], intentIdentifiers: [])])
    }

    nonisolated static func isOne(_ request: UNNotificationRequest) -> Bool { request.identifier.hasPrefix(prefix) }

    /// - Parameter asks: may ask for the permissions, which happens with the first task that has a time or a place.
    static func schedule(_ plan: Plan, asks: Bool) async {
        let center = UNUserNotificationCenter.current()
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        if !plan.isEmpty {
            let status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined, !asks { return }
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        }
        if !plan.places.isEmpty, asks, location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        var requests = plan.times.map { alert in
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: alert.at)
            return request(alert.id, alert.title, alert.detail, UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        }
        if seesPlaces {
            requests += plan.places.map { alert in
                let region = CLCircularRegion(center: CLLocationCoordinate2D(latitude: alert.place.latitude, longitude: alert.place.longitude), radius: TaskPlaceAlert.radius, identifier: prefix + alert.id)
                (region.notifyOnEntry, region.notifyOnExit) = (true, false)
                // Each arrival alerts until the task is done.
                return request(alert.id + atPlace, alert.title, alert.detail, UNLocationNotificationTrigger(region: region, repeats: true))
            }
        }
        center.removePendingNotificationRequests(withIdentifiers: Array(Set(old).subtracting(requests.map(\.identifier))))
        // The same identifier replaces the older alert of the task.
        for request in requests { try? await center.add(request) }
    }

    private static func request(_ id: String, _ title: String, _ detail: String, _ trigger: UNNotificationTrigger) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        (content.title, content.body, content.sound, content.categoryIdentifier, content.interruptionLevel) = (title, detail, .default, category, .timeSensitive)
        return UNNotificationRequest(identifier: prefix + id, content: content, trigger: trigger)
    }

    /// Done and Tomorrow work without opening the app. A tap on the alert opens the task.
    static func answer(_ request: String, action: String) async {
        let name = request.dropFirst(prefix.count), id = String(name.hasSuffix(atPlace) ? name.dropLast(atPlace.count) : name)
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
        await schedule(Plan.of(book.records, store: Vault.records), asks: false)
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
        await schedule(Plan.of(records, store: store), asks: false)
    }
}
