import SjelKit
import SwiftUI

/// The scans on this Mac, and beside them the same rooms in the web app, with its photo view and layouts.
struct RoomsPage: View {
    private enum Source: String, CaseIterable {
        case mac = "This Mac"
        case web = "Web"
    }

    /// Nil with a test vault and on a Mac without the address. Then the scans are the whole page.
    let server: URL?
    @AppStorage("rooms.source") private var source = Source.mac

    var body: some View {
        if let server {
            Group {
                switch source {
                case .mac: RoomsView()
                case .web: SjelWebScreen(server: server, path: "rooms")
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
