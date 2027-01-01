import SwiftUI
import Testing
@testable import Sjel

@MainActor struct ServicesViewTests {
    @Test func loginItemsLinkSurvivesAnEmptyOrUnreadableInventory() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let destination = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        let notes = ["", "Showing Open at Login. Check Background App Activity in Settings.",
                     "Login Items unavailable. Allow System Events in Privacy & Security → Automation, then refresh."]
        var linkHeight = 0
        for (index, note) in notes.enumerated() {
            let data = Data("""
                {"checked_at":"now","note":"","login_items":{"settings":"\(destination)","note":"\(note)"},
                 "summary":{"listening_processes":0,"non_loopback":0,"dev_processes":0,"sjel_services":0,
                            "background_services":0,"attention":0},"ports":[],"services":[]}
                """.utf8)
            let items = try decoder.decode(ServicesSnapshot.self, from: data).loginItems
            #expect(items.settings.absoluteString == destination)
            #expect(items.note == note)
            for scheme in [ColorScheme.light, .dark] {
                let row = LoginItemsRow(items: items).padding().environment(\.dynamicTypeSize, .accessibility5)
                let image = try #require(TodaySnapshotTests.render(row, width: 360, scheme: scheme))
                if note.isEmpty {
                    linkHeight = image.pixelsHigh
                } else {
                    #expect(image.pixelsHigh > linkHeight, "The status must be visible above the shortcut.")
                }
                try TodaySnapshotTests.save(image, as: "login-items-\(index)-\(scheme)")
            }
        }
    }
}
