import SwiftUI

/// The content of each `AppSheet`.
struct AppSheetView: View {
    let sheet: AppSheet
    let services: AppServices
    let navigator: AppNavigator

    var body: some View {
        switch sheet {
        case .headphoneAlarm:
            page("Done") {
                HeadphoneAlarmView(soundscape: services.soundscape, sleep: services.sleep, monitor: services.arrivalMonitor)
            }
        case .homelab:
            page("Done") { HomelabPage() }
        case .settings:
            SettingsView(soundscape: services.soundscape, health: services.health, preferences: services.preferences, onChooseVault: services.chooseVault)
        case .note(let dictate):
            page("Cancel", onClose: {
                services.noteRecording.cancel()
                QuickNoteDraft.discard()
            }) { QuickNoteView(startsDictation: dictate, recording: services.noteRecording) }
        case .capture:
            page("Close", onClose: { services.vaultContents.reload(services.vault) }) {
                CaptureView(tray: services.captureTray, camera: services.captureCamera, flats: services.vaultContents.flats, support: .here)
            }
        case .quick: QuickCaptureSheet()
        case .checkIn(let mood):
            MoodCheckInSheet(store: services.reflect, initialMood: mood)
        case .ticket(let file):
            TicketImportSheet(initialFile: file) { _ in Task { await services.loadTrips() } }
        }
    }

    private func page(_ close: String, onClose: @escaping () -> Void = {}, @ViewBuilder content: () -> some View) -> some View {
        NavigationStack {
            content().toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(close) {
                        onClose()
                        navigator.sheet = nil
                    }
                }
            }
        }
    }
}
