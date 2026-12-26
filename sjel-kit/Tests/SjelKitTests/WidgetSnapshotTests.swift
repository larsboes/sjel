import Foundation
import Testing
@testable import SjelKit

@Suite("Widget Snapshots")
struct WidgetSnapshotTests {
    @Test("Today, Sleep, and Trip snapshots round-trip through SjelWidgetStore")
    func roundTripSnapshots() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sjel-widget-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_797_410_400)
        let today = SjelTodaySnapshot(
            updatedAt: now,
            items: [
                .init(id: "dep", title: "ICE 542 → Berlin", detail: "Departs 10:15", symbol: "tram.fill", routeURL: "sjel://transit", isLead: true),
                .init(id: "tasks", title: "4 tasks open", detail: "Ship widgets", symbol: "checklist", routeURL: "sjel://today", isLead: false)
            ],
            openTasksCount: 4,
            overdueTasksCount: 1,
            decisionsCount: 2,
            decisionsUrgent: true,
            nextEventTitle: "Design review",
            nextEventTime: now.addingTimeInterval(3600)
        )
        today.save(customDirectory: dir)
        #expect(SjelTodaySnapshot.load(customDirectory: dir) == today)

        let sleep = SjelSleepSnapshot(
            updatedAt: now,
            lastNightHours: 7.5,
            weekAverageHours: 7.2,
            recoveryScore: 84,
            recoveryState: "Steady",
            circadianPhase: "Daylight",
            isNightActive: false,
            wakeTarget: nil,
            recentNightHours: [7.0, 6.5, 7.5, 8.0, 7.5],
            insight: "Steady week"
        )
        sleep.save(customDirectory: dir)
        #expect(SjelSleepSnapshot.load(customDirectory: dir) == sleep)

        let trip = SjelTripSnapshot(
            updatedAt: now,
            code: "ICE 542",
            origin: "Hamburg Hbf",
            destination: "Berlin Hbf",
            departs: now.addingTimeInterval(1800),
            arrives: now.addingTimeInterval(16200),
            platform: "4",
            platformChanged: true,
            delayMin: 12,
            isFlight: false,
            note: "Platform changed"
        )
        trip.save(customDirectory: dir)
        let loadedTrip = SjelTripSnapshot.load(customDirectory: dir)
        #expect(loadedTrip == trip)
        #expect(loadedTrip.hasBookedLeg)
    }
}
