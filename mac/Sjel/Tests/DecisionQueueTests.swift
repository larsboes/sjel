import Foundation
import Testing
@testable import Sjel

enum DecisionQueueTests {
    @Test static func latestFullGateWins() throws {
        let log = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: log) }
        let now = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 10)))
        let failed = #"{"at":"2026-12-27T02:10:00","mode":"--all","checks":{"mac/Sjel":{"status":1},"docs":{"status":0}}}"#
        let changed = #"{"at":"2026-12-27T03:00:00","mode":"--changed","checks":{}}"#
        try [failed, changed, "{"].joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        #expect(DecisionQueueSnapshot.lastNightlyGateFailure(at: log, now: now) == "Failed: mac/Sjel")
        #expect(DecisionQueueSnapshot.lastNightlyGateFailure(at: log, now: now.addingTimeInterval(48 * 3600)) == nil)
        let passed = changed.replacingOccurrences(of: "--changed", with: "--all")
        try [failed, passed].joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
        #expect(DecisionQueueSnapshot.lastNightlyGateFailure(at: log, now: now) == nil)
    }

    @Test static func main() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = Date(timeIntervalSince1970: 1_797_292_800)
        var facts = DecisionQueue.Facts()
        #expect(DecisionQueue.items(facts, now: now, calendar: calendar).isEmpty, "Empty facts must give an empty queue.")

        facts.securityCount = 5
        facts.securityFirstTitle = "Flutter · 1.0.0 → 3.41.0"
        facts.securitySnoozeID = "security-abc"
        facts.coverageIssue = "Run a full scan."
        facts.backupCompletedAt = now.addingTimeInterval(-8 * 86_400)
        facts.photosDueLater = 2
        facts.photosBatchRemaining = 3
        facts.vaultInboxCount = 4
        facts.projectUpdates = 0
        let items = DecisionQueue.items(facts, now: now, calendar: calendar)
        #expect(items.map(\.source) == [.security, .coverage, .backup, .photos, .photoBatch, .vaultInbox], "\(items.map(\.source))")
        // Security plus coverage equals the sidebar badge (`SecurityDecisions.badge`).
        #expect(items.filter { $0.source == .security || $0.source == .coverage }.reduce(0) { $0 + $1.count } == 6)
        #expect(items.first { $0.source == .photos }?.count == 2)

        let daily = DecisionQueue.daily(items, snoozed: ["vault-backup", "coverage"])
        #expect(daily.map(\.source) == [.security, .coverage, .photos], "A photo batch, the inbox and project updates stay off Today; coverage ignores a snooze.")

        facts.securityUrgent = true
        facts.backupCompletedAt = now.addingTimeInterval(-6 * 86_400)
        let urgent = DecisionQueue.items(facts, now: now, calendar: calendar)
        #expect(urgent.first?.urgent == true && urgent.first?.canSnooze == false)
        #expect(!urgent.contains { $0.source == .backup }, "A 6-day-old backup is not overdue.")
        #expect(DecisionQueue.daily(urgent, snoozed: ["security-abc"]).first?.source == .security)

        facts.sjelUpdate = .changesAvailable
        let withUpdate = DecisionQueue.items(facts, now: now, calendar: calendar)
        #expect(withUpdate.contains { $0.source == .sjelUpdate }, "The sweep lists a pending Sjel rebuild.")
        #expect(!DecisionQueue.daily(withUpdate, snoozed: []).contains { $0.source == .sjelUpdate },
                     "Today leaves a Sjel rebuild to the update banner.")

        facts.nightlyGateFailure = "2 checks failed: mac/Sjel, ios/Sjel"
        let withNightly = DecisionQueue.items(facts, now: now, calendar: calendar)
        #expect(DecisionQueue.daily(withNightly, snoozed: []).contains { $0.source == .nightlyGate })
        #expect(!DecisionQueue.daily(withNightly, snoozed: ["nightly-gate"]).contains { $0.source == .nightlyGate })

        print("Passed DecisionQueueTests: order, badge total, daily filter, snoozes, urgency, backup age and nightly gate.")
    }
}
