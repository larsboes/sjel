import SwiftUI

/// Everything the shell shows as a sheet. One value, so a link that opens a sheet replaces the sheet on screen.
enum AppSheet: Identifiable, Equatable {
    case headphoneAlarm
    case homelab
    case settings
    case note(dictate: Bool)
    /// One field for a task, an idea or a note.
    case quick
    /// The camera and the tray for items, shelves, documents and codes.
    case capture
    case checkIn(MoodLevel?)
    /// The file is a boarding pass or ticket opened from Mail, Files or the share sheet.
    case ticket(URL?)

    var id: String {
        switch self {
        case .headphoneAlarm: "headphoneAlarm"
        case .homelab: "homelab"
        case .settings: "settings"
        case .note(let dictate): dictate ? "dictate" : "note"
        case .capture: "capture"
        case .quick: "quick"
        case .checkIn: "checkIn"
        case .ticket(let url): "ticket\(url?.absoluteString ?? "")"
        }
    }
}

/// The Capture (+) menu on Today and in the Library.
struct CaptureMenu: View {
    @Environment(Vault.self) private var vault
    let present: (AppSheet) -> Void

    var body: some View {
        Menu {
            Button("Task or Idea", systemImage: "checkmark.circle") { present(.quick) }
            // Photos wait in their tray and a check-in also saves without a vault. The others write into the vault only.
            Button("Photo & Scan", systemImage: "camera.viewfinder") { present(.capture) }
            Group {
                Button("Note", systemImage: "square.and.pencil") { present(.note(dictate: false)) }
                Button("Dictate", systemImage: "mic") { present(.note(dictate: true)) }
                Button("Import Ticket", systemImage: "ticket") { present(.ticket(nil)) }
            }
            .disabled(vault.root == nil)
            Button("Check-in", systemImage: "sun.horizon") { present(.checkIn(nil)) }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Capture")
        .accessibilityIdentifier("sjel.ios.capture")
    }
}
