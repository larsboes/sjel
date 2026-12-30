import HomelabKit
import SjelKit
import SoundscapeKit
import SwiftUI

enum SjelAppearance: String, CaseIterable, Identifiable {
    case system = "System"
    case dark = "Dark"
    case light = "Light"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .dark: .dark
        case .light: .light
        }
    }
}

/// The one settings sheet: appearance, vault folder, Apple Health, reminders and homelab alerts.
struct SettingsView: View {
    @Environment(Vault.self) private var vault
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @AppStorage("sjel.appearance") private var appearance: SjelAppearance = .system
    let soundscape: SoundscapePlayer
    let health: HealthSync
    let preferences: SjelPreferencesStore
    let onChooseVault: (URL) -> Void
    @State private var picking = false
    @State private var remindersEnabled = ReflectNotificationManager.isEnabled
    @State private var remindersRefused = false
    @State private var push = HomelabPush.shared

    var body: some View {
        NavigationStack {
            SjelForm(hour: TodayClock.hour) {
                Section {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(SjelAppearance.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .accessibilityIdentifier("sjel.settings.appearance")
                }
                Section("Vault") {
                    LabeledContent("Folder", value: vault.root?.lastPathComponent ?? "None")
                    Button(vault.root == nil ? "Choose Vault" : "Change Vault") { picking = true }
                        .accessibilityIdentifier("sjel.settings.vault")
                    if let error = vault.lastError { Text(error).foregroundStyle(.red) }
                }
                Section {
                    NavigationLink("Calendars") {
                        SjelForm(hour: TodayClock.hour) {
                            CalendarChoiceSections()
                            Section {} footer: { Text("Today and its widget show these calendars. The Mac has its own choice.") }
                        }
                        .navigationTitle("Calendars").navigationBarTitleDisplayMode(.inline)
                    }
                    .accessibilityIdentifier("sjel.settings.calendars")
                    NavigationLink("Today") {
                        SjelForm(hour: TodayClock.hour) { SjelPreferencesSections(store: preferences) }
                            .navigationTitle("Today").navigationBarTitleDisplayMode(.inline)
                    }
                    .accessibilityIdentifier("sjel.settings.adaptivity")
                    NavigationLink("Screens") { MoreScreensPage(inSettings: true) }
                        .accessibilityIdentifier("sjel.settings.screens")
                }
                Section {
                    if let summary = soundscape.healthSummary {
                        LabeledContent("Recovery", value: "\(summary.recoveryState.rawValue) \(summary.recoveryScore)%")
                        if let hours = summary.lastSleepHours {
                            LabeledContent("Last sleep", value: String(format: "%.1f h", hours))
                        }
                        if let hrv = summary.hrvMs {
                            LabeledContent("Heart rate variability", value: "\(Int(hrv.rounded())) ms")
                        }
                        if let rate = summary.restingHeartRate {
                            LabeledContent("Resting heart rate", value: "\(Int(rate.rounded())) bpm")
                        }
                    }
                    Button {
                        Task { await health.sync(vault: vault, soundscape: soundscape) }
                    } label: {
                        HStack {
                            Text("Sync Apple Health")
                            Spacer()
                            if health.syncing { ProgressView() }
                        }
                    }
                    .disabled(health.syncing)
                    .accessibilityIdentifier("sjel.settings.health")
                } header: {
                    Text("Apple Health")
                } footer: {
                    Text(health.status ?? "Sleep, heart rate variability and resting heart rate tune the sound and the wake-up.")
                }
                Section {
                    Toggle("Daily reminders", isOn: Binding(get: { remindersEnabled }, set: setReminders))
                        .accessibilityIdentifier("sjel.settings.reminders")
                } footer: {
                    Text(remindersRefused
                        ? "Notifications are off for Sjel. Allow them in iOS Settings."
                        : "A card in the morning and a check-in in the evening.")
                }
                Section {
                    Toggle("Homelab alerts", isOn: Binding(get: { push.isEnabled }, set: { on in Task { await push.setEnabled(on) } }))
                        .accessibilityIdentifier("sjel.settings.homelabAlerts")
                } footer: {
                    Text(push.stateText)
                }
                Section {
                    Button("Open iOS Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result { onChooseVault(url) }
            }
        }
        .preferredColorScheme(appearance.colorScheme)
    }

    private func setReminders(_ on: Bool) {
        guard on != remindersEnabled else { return }
        Task {
            remindersEnabled = await ReflectNotificationManager.toggle()
            remindersRefused = on && !remindersEnabled
        }
    }
}
