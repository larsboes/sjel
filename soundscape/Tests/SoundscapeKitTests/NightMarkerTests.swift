import XCTest
@testable import SoundscapeKit

@MainActor
final class NightMarkerTests: XCTestCase {
    /// The install scripts read this file. It must exist for the whole night and vanish at stop.
    func testMarkerFollowsTheNightAndNap() throws {
        let suiteName = "night-marker-\(UUID())"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "night-marker-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = NightMarkerStore(fileURL: folder.appending(path: NightMarker.fileName))
        let controller = SleepCycleController(logStore: NightLogStore(fileURL: folder.appending(path: "nights.json")),
                                              defaults: defaults, nightMarker: store)
        let player = SoundscapePlayer.isolated()
        let start = Date(timeIntervalSince1970: 1_764_000_000)
        XCTAssertNil(store.load())

        controller.startNight(player: player, now: start)
        let night = try XCTUnwrap(store.load())
        XCTAssertEqual(night.kind, "overnight")
        XCTAssertEqual(night.phase, "windDown")
        XCTAssertEqual(night.startedAt, start)
        XCTAssertGreaterThan(night.endsBy, start)
        XCTAssertTrue(night.isCurrent(at: start))
        XCTAssertFalse(night.isCurrent(at: night.endsBy.addingTimeInterval(NightMarker.staleAfter + 1)))
        controller.stop(player: player, now: start.addingTimeInterval(60))
        XCTAssertNil(store.load())

        controller.startNap(kind: .powerNap, player: player, now: start)
        XCTAssertEqual(store.load()?.kind, "powerNap")
        controller.stop(player: player, now: start.addingTimeInterval(60))
        XCTAssertNil(store.load())
    }

    /// iOS can end the app during a night. The marker must not block installs after the next launch.
    func testLaunchRemovesTheMarkerOfANightThatEndedWithTheApp() throws {
        let suiteName = "night-marker-\(UUID())"
        let defaults = UserDefaults(suiteName: testSuite(suiteName))!
        defer { defaults.removePersistentDomain(forName: testSuite(suiteName)) }
        let folder = FileManager.default.temporaryDirectory.appending(path: "night-marker-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = NightMarkerStore(fileURL: folder.appending(path: NightMarker.fileName))
        store.save(NightMarker(kind: "overnight", phase: "windDown", startedAt: Date(),
                               endsBy: Date().addingTimeInterval(3600), device: "iPhone"))
        XCTAssertNotNil(store.load())

        _ = SleepCycleController(logStore: NightLogStore(fileURL: folder.appending(path: "nights.json")),
                                 defaults: defaults, nightMarker: store)
        XCTAssertNil(store.load())
    }

    func testDisabledStoreWritesNothing() {
        NightMarkerStore.disabled.save(NightMarker(kind: "overnight", phase: "asleep", startedAt: Date(),
                                                   endsBy: Date(), device: "Mac"))
        XCTAssertNil(NightMarkerStore.disabled.load())
    }
}
