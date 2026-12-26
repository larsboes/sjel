import Foundation
import RoomsKit
import Testing
@testable import Sjel

@Suite("Sjel Mac App Integration Tests")
struct SjelMacUnitTests {
    @Test("MacOnDeviceIntelligence uses SjelPaths.vault as its single source of truth")
    func defaultVaultRootMatchesSjelPaths() {
        #expect(MacOnDeviceIntelligence.resolveDefaultVaultRoot() == SjelPaths.vault)
    }

    @Test("Handoff round-trips Mac destinations and Soundscape modes")
    func handoffContract() {
        let info = SjelHandoff.makeUserInfo(destination: .soundscape, soundscapeMode: "focus")
        #expect(SjelHandoff.destination(from: info) == .soundscape)
        #expect(SjelHandoff.soundscapeMode(from: info) == "focus")
    }

    @Test("The commute names the closed road from rail's file, also from an older one")
    func commuteRoad() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "commute-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        func snapshot(_ road: String) throws -> CommuteSnapshot {
            try Data(#"{"origin":"Hamburg Hbf","destination":"Bremen Hbf","corridors":[],"road_status":\#(road)}"#.utf8).write(to: file)
            return try #require(CommuteSnapshot.load(from: file))
        }
        let closed = try snapshot(#"{"highway":"A1","section":"Example bridge","road_closed":true}"#)
        #expect(closed.origin == "Hamburg Hbf" && closed.destination == "Bremen Hbf")
        #expect(closed.closedRoad?.name == "A1 Example bridge" && closed.closedRoad?.shortName == "A1")
        #expect(try snapshot(#"{"highway":"A1","road_closed":true}"#).closedRoad?.name == "A1")
        #expect(try snapshot(#"{"road_closed":true}"#).closedRoad?.name == "Road")
        #expect(try snapshot(#"{"highway":"A1","section":"Example bridge","road_closed":false}"#).closedRoad == nil)
    }

    @Test("rail starts as a script, because uv installs no rail command")
    func railArguments() {
        #expect(CommuteSnapshot.railArguments(["commute", "check"]).suffix(3) == ["rail.py", "commute", "check"])
    }

    @Test("Today's reminders list overdue first, then by due time, undated last")
    func reminderOrder() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rows = [
            TodayReminder(id: "c", title: "No date", list: "Inbox", due: nil),
            TodayReminder(id: "b", title: "Later", list: "Inbox", due: now.addingTimeInterval(3600)),
            TodayReminder(id: "a", title: "Overdue", list: "Inbox", due: now.addingTimeInterval(-86_400)),
        ]
        #expect(rows.sorted(by: TodayReminder.rank).map(\.id) == ["a", "b", "c"])
    }
}
