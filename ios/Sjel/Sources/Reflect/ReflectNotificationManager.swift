import Foundation
import UserNotifications

@MainActor
enum ReflectNotificationManager {
    private static let morningID = "sjel.reflect.morning"
    private static let eveningID = "sjel.reflect.evening"
    private static let enabledKey = "reflectDailyRemindersEnabled"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static func toggle() async -> Bool {
        if isEnabled {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [morningID, eveningID])
            isEnabled = false
            return false
        } else {
            let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return false }
            scheduleDaily(id: morningID, hour: 8, minute: 30, title: "Daily Word & Affirmation", body: "Take 30 seconds to review today's card in Sjel.")
            scheduleDaily(id: eveningID, hour: 20, minute: 30, title: "Evening Check-In", body: "How did today feel? Log a quick mood check-in to your vault.")
            isEnabled = true
            return true
        }
    }

    private static func scheduleDaily(id: String, hour: Int, minute: Int, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        var date = DateComponents()
        date.hour = hour
        date.minute = minute
        let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: true)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }
}
