import SjelKit
import SwiftUI

/// The rooms of the web app. Training, own item models and clearance checks are in the scans on this Mac, until the web page has them.
struct RoomsPage: View {
    private enum Source: String, CaseIterable {
        case rooms = "Rooms"
        case scans = "Scans on This Mac"
    }

    /// Nil with a test vault and on a Mac without the address. Then the scans are the whole page.
    let server: URL?
    @AppStorage("rooms.source") private var source = Source.rooms

    var body: some View {
        if let server {
            Group {
                switch source {
                case .rooms: SjelWebScreen(server: server, path: "rooms")
                case .scans: RoomsView()
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $source) {
                        ForEach(Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("sjel.rooms.sourcePicker")
                }
            }
        } else {
            RoomsView()
        }
    }
}
