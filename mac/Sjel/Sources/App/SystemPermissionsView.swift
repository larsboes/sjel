import SjelKit
import AppKit
import CoreBluetooth
import EventKit
import Photos
import SwiftUI
import UserNotifications

private enum PermissionState: Equatable {
    case checking, notRequested, allowed, limited(String), denied, restricted, unknown

    var title: String {
        switch self {
        case .checking: "Checking…"
        case .notRequested: "Not requested"
        case .allowed: "Allowed"
        case .limited(let message): message
        case .denied: "Not allowed"
        case .restricted: "Restricted by macOS"
        case .unknown: "Check in System Settings"
        }
    }

    var icon: String {
        switch self {
        case .allowed: "checkmark.circle"
        case .limited, .denied, .restricted: "exclamationmark.circle"
        default: "circle.dotted"
        }
    }

    var color: Color {
        switch self {
        case .allowed: .green
        case .limited, .denied, .restricted: .orange
        default: .secondary
        }
    }
}

private enum MacPermission: String, CaseIterable, Identifiable {
    case photos = "Photos"
    case calendars = "Calendars"
    case reminders = "Reminders"
    case bluetooth = "Bluetooth"
    case notifications = "Notifications"

    var id: Self { self }

    var purpose: String {
        switch self {
        case .photos: "Review photos and create albums you confirm."
        case .calendars: "Show your next events on Today and check calendars for duplicates, without editing them."
        case .reminders: "Show reminders due today on Today and mark one done when you ask."
        case .bluetooth: "Control noise cancellation on paired Sony headphones."
        case .notifications: "Show and play sound for Soundscape bedtime reminders."
        }
    }

    var symbol: String {
        switch self {
        case .photos: "photo.on.rectangle"
        case .calendars: "calendar"
        case .reminders: "checklist"
        case .bluetooth: "headphones"
        case .notifications: "bell"
        }
    }

    var settingsURL: URL {
        let route = self == .notifications
            ? "com.apple.Notifications-Settings.extension"
            : "com.apple.settings.PrivacySecurity.extension?Privacy_\(rawValue)"
        return URL(string: "x-apple.systempreferences:\(route)")!
    }

    var settingsPath: String {
        self == .notifications ? "System Settings → Notifications" : "System Settings → Privacy & Security → \(rawValue)"
    }

    func canRequest(from state: PermissionState) -> Bool {
        if self == .bluetooth { return false }
        if case .limited = state { return self == .calendars }
        return state == .notRequested
    }

    func status() async -> PermissionState {
        switch self {
        case .photos:
            switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
            case .authorized: return .allowed
            case .limited: return .limited("Selected photos only")
            case .notDetermined: return .notRequested
            case .denied: return .denied
            case .restricted: return .restricted
            @unknown default: return .unknown
            }
        case .calendars, .reminders:
            switch EKEventStore.authorizationStatus(for: self == .calendars ? .event : .reminder) {
            case .fullAccess: return .allowed
            case .writeOnly: return .limited("Add events only")
            case .notDetermined: return .notRequested
            case .denied: return .denied
            case .restricted: return .restricted
            @unknown default: return .unknown
            }
        case .bluetooth:
            switch CBManager.authorization {
            case .allowedAlways: return .allowed
            case .notDetermined: return .notRequested
            case .denied: return .denied
            case .restricted: return .restricted
            @unknown default: return .unknown
            }
        case .notifications:
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            switch settings.authorizationStatus {
            case .authorized:
                return settings.alertSetting == .enabled && settings.soundSetting == .enabled
                    ? .allowed : .limited("Alerts or sounds off")
            case .notDetermined: return .notRequested
            case .denied: return .denied
            case .provisional: return .limited("Delivered quietly")
            @unknown default: return .unknown
            }
        }
    }

    func request() async throws {
        switch self {
        case .photos: _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        case .calendars: _ = try await EKEventStore().requestFullAccessToEvents()
        case .reminders: _ = try await EKEventStore().requestFullAccessToReminders()
        case .notifications: _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        case .bluetooth: break // The Sony feature uses Classic Bluetooth; do not start a BLE scan to trigger a prompt.
        }
    }
}

struct SystemPermissionsView: View {
    let openSonyHeadphones: () -> Void
    @State private var statuses: [MacPermission: PermissionState] = [:]
    @State private var requesting: MacPermission?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                ForEach(MacPermission.allCases, content: permissionRow)
            } header: {
                Text("macOS permissions")
            } footer: {
                Text("Choose only the features you use. For an app that isn’t listed yet, request access here or use the feature first. macOS asks you to approve it.")
            }

            Section("Installed app") {
                LabeledContent {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Bundle.main.bundleURL.lastPathComponent)
                            Text("Drag only into a pane that accepts apps. The permissions above use macOS prompts and switches instead.")
                                .font(.callout)
                                .foregroundStyle(SjelText.secondary)
                        }
                    } icon: {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                            .resizable()
                            .frame(width: 32, height: 32)
                    }
                    .contentShape(.rect)
                    .draggable(Bundle.main.bundleURL)
                    .help("Drag the installed app")
                }
            }
        }
        .formStyle(.grouped)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
        .alert("Couldn’t complete the action", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func permissionRow(_ permission: MacPermission) -> some View {
        let state = statuses[permission, default: .checking]
        return LabeledContent {
            HStack {
                if permission.canRequest(from: state) {
                    Button(requesting == permission ? "Requesting…" : "Request Access…") {
                        Task { await request(permission) }
                    }
                    .disabled(requesting != nil)
                    .accessibilityLabel("Request \(permission.rawValue) access")
                } else if permission == .bluetooth && state == .notRequested {
                    Button("Sony Headphones…", action: openSonyHeadphones)
                }
                Button("Open Settings…") {
                    if !NSWorkspace.shared.open(permission.settingsURL) {
                        error = "Open \(permission.settingsPath) to change access."
                    }
                }
                .accessibilityLabel("Open \(permission.rawValue) Settings")
                .help(permission.settingsPath)
            }
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(permission.rawValue)
                    Text(permission.purpose).font(.callout).foregroundStyle(SjelText.secondary)
                    Label(state.title, systemImage: state.icon).font(.callout).foregroundStyle(state.color)
                }
            } icon: {
                Image(systemName: permission.symbol)
            }
        }
    }

    private func refresh() async {
        for permission in MacPermission.allCases {
            statuses[permission] = await permission.status()
        }
    }

    private func request(_ permission: MacPermission) async {
        guard requesting == nil else { return }
        requesting = permission
        defer { requesting = nil }
        do {
            try await permission.request()
        } catch {
            self.error = "\(error.localizedDescription)\n\nCheck \(permission.settingsPath)."
        }
        statuses[permission] = await permission.status()
    }
}
