import SjelKit
import SwiftUI

/// Sjel's settings window.
struct MacSettingsView: View {
    let preferences: SjelPreferencesStore
    let openSonyHeadphones: () -> Void

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { SystemPermissionsView(openSonyHeadphones: openSonyHeadphones) }
            Tab("Appearance", systemImage: "paintbrush") {
                Form { AppearanceSettingsSection() }
                    .formStyle(.grouped)
            }
            Tab("Today", systemImage: "slider.horizontal.3") {
                Form { SjelPreferencesSections(store: preferences) }
                    .formStyle(.grouped)
            }
            Tab("Calendars", systemImage: "calendar") {
                Form {
                    CalendarChoiceSections()
                    Section {} footer: { Text("Today and its widget show these calendars. The iPhone has its own choice.") }
                }
                .formStyle(.grouped)
            }
            Tab("Keys", systemImage: "key") { KeysSettingsView() }
        }
    }
}
