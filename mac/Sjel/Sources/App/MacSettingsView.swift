import SjelKit
import SwiftUI

/// Sjel's settings window.
struct MacSettingsView: View {
    let preferences: SjelPreferencesStore
    let openSonyHeadphones: () -> Void

    var body: some View {
        @Bindable var settings = ConnectionSettings.shared
        TabView(selection: $settings.tab) {
            Tab("General", systemImage: "gearshape", value: .general) { SystemPermissionsView(openSonyHeadphones: openSonyHeadphones) }
            Tab("Appearance", systemImage: "paintbrush", value: .appearance) {
                Form { AppearanceSettingsSection() }
                    .formStyle(.grouped)
            }
            Tab("Today", systemImage: "slider.horizontal.3", value: .today) {
                Form { SjelPreferencesSections(store: preferences) }
                    .formStyle(.grouped)
            }
            Tab("Screens", systemImage: "square.grid.2x2", value: .screens) { ScreensSettings() }
            Tab("Calendars", systemImage: "calendar", value: .calendars) {
                Form {
                    CalendarChoiceSections()
                    Section {} footer: { Text("Today and its widget show these calendars. The iPhone has its own choice.") }
                }
                .formStyle(.grouped)
            }
            Tab("Connections", systemImage: "key", value: .connections) { KeysSettingsView() }
        }
    }
}

/// Which tools the sidebar, the tabs and the popover list.
private struct ScreensSettings: View {
    private let choice = ScreenChoice.shared

    var body: some View {
        Form {
            ForEach(SjelTool.Group.allCases, id: \.self) { group in
                Section(group.rawValue) {
                    ForEach(group.tools, id: \.self) { tool in
                        Toggle(isOn: Binding { tool.isShown } set: { choice.show($0, tool.info.name, byDefault: tool.isShownByDefault) }) {
                            Label(tool.info.title, systemImage: tool.info.symbol)
                        }
                        .accessibilityIdentifier("sjel.screens.\(tool.info.name)")
                    }
                }
            }
            Section {} footer: { Text("⌘K finds every screen, also one that is off. The iPhone has its own choice.") }
        }
        .formStyle(.grouped)
    }
}
