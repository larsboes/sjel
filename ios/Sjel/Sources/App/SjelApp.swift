import HomelabKit
import SoundscapeKit
import SwiftUI
import UserNotifications

@main
struct SjelApp: App {
    @UIApplicationDelegateAdaptor(SjelAppDelegate.self) private var appDelegate
    @State private var vault = Vault()
    @State private var soundscape: SoundscapePlayer

    init() {
        let player = SoundscapePlayer()
        player.registerForIntents()
        _soundscape = State(initialValue: player)
    }

    var body: some SwiftUI.Scene {
        WindowGroup {
            AppShell(vault: vault, soundscape: soundscape)
                // iOS 27 shows system blue with NSAccentColorName alone.
                .tint(Color("AccentColor"))
                .environment(vault)
        }
        // An alert that was made on the Mac also rings when the app stays closed.
        .backgroundTask(.appRefresh(TaskAlerts.refreshID)) { await TaskAlerts.refresh() }
    }
}

/// Push registration for homelab alerts (HomelabKit `HomelabPush`) and taps on notifications.
final class SjelAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        TaskAlerts.register()
        HomelabPush.shared.renewIfEnabled()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await HomelabPush.shared.didRegister(deviceToken: deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        HomelabPush.shared.didFail(error)
    }

    /// In the foreground, show homelab alerts and tasks. Other notifications stay hidden, as without a delegate.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        TaskAlerts.isOne(notification.request) || PushReference(userInfo: notification.request.content.userInfo) != nil ? [.banner, .list, .sound] : []
    }

    /// A tap on a homelab alert opens Homelab (`SjelRoute.homelab`).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        if TaskAlerts.isOne(response.notification.request) { return await TaskAlerts.answer(response.notification.request.identifier, action: response.actionIdentifier) }
        guard PushReference(userInfo: response.notification.request.content.userInfo) != nil else { return }
        await MainActor.run { UIApplication.shared.open(HomelabPush.tapURL) }
    }
}
