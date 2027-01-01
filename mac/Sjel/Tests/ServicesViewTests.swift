import ServiceManagement
import SwiftUI
import Testing
@testable import Sjel

@MainActor struct ServicesViewTests {
    private func helper(_ id: String, kind: String = "launch-agent", group: String = "Runner",
                        status: SMAppService.Status = .enabled) throws -> ServiceItem {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = Data("""
            {"id":"\(id)","title":"\(id)","label":"example.\(id)","kind":"\(kind)","state":"stopped",
             "owner":"sjel","path":"/Library/LaunchAgents/example.\(id).plist","explanation":"Scheduled helper.",
             "sjel_source":"","attention":false,"helper_group":"\(group)"}
            """.utf8)
        var item = try decoder.decode(ServiceItem.self, from: data)
        item.readPermission { url in
            #expect(url.lastPathComponent == "example.\(id).plist")
            return status
        }
        return item
    }

    @Test func permissionsAreIndependentOfActivity() throws {
        let allowed = try helper("Backup")
        #expect(allowed.permission == .allowed && allowed.state == "stopped")
        #expect(try helper("Sync", kind: "launch-daemon", status: .requiresApproval).permission == .approval)
        #expect(try helper("Index", status: .notRegistered).permission == .unregistered)
        #expect(try helper("Missing", status: .notFound).permission == .unknown)
        for kind in ["login-item", "docker", "brew"] {
            #expect(try helper("Other", kind: kind, group: "").permission == nil)
        }
    }

    @Test func helpersStayDistinctAndSearchRevealsEveryMatch() throws {
        let items = try [helper("Backup"), helper("Update", group: ""), helper("Sync", status: .requiresApproval),
                         helper("Archive", group: "Other", status: .notFound)]
        let rows = ServiceRows(items: items, searching: false, stoppingID: nil) { _, _ in }
        #expect(rows.groups.map { $0.map(\.id) } == [["Backup", "Sync"], ["Update"], ["Archive"]])
        let matches = ServiceRows(items: items, searching: true, stoppingID: nil) { _, _ in }
        #expect(matches.groups.map { $0.count } == [1, 1, 1, 1])
        for scheme in [ColorScheme.light, .dark] {
            let image = try #require(TodaySnapshotTests.render(rows.padding(), width: 580, scheme: scheme))
            let full = try #require(TodaySnapshotTests.render(matches.padding(), width: 580, scheme: scheme))
            #expect(image.pixelsHigh < full.pixelsHigh)
            try TodaySnapshotTests.save(image, as: "helpers-\(scheme)")
            try TodaySnapshotTests.save(full, as: "search-\(scheme)")
        }
    }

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
