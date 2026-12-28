import AppKit
import Foundation
import os
import Testing
@testable import Sjel

struct MacRuntimeEfficiencyTests {
    @Test func hardwareGuardSkipsOnlyNominalACAfterInitialReconcile() {
        let ac = HardwareGuard.Power(onBattery: false, charge: 100)
        let battery = HardwareGuard.Power(onBattery: true, charge: 80)

        // Initial check always runs so any leftover paused state is reconciled.
        #expect(HardwareGuard.shouldReconcile(
            hasCheckedOnce: false, thermal: .nominal, power: ac,
            lastPausedCount: 0, lastThermal: nil, lastPower: nil
        ))
        // Idle steady-state nominal + AC + nothing paused skips Python spawn.
        #expect(!HardwareGuard.shouldReconcile(
            hasCheckedOnce: true, thermal: .nominal, power: ac,
            lastPausedCount: 0, lastThermal: .nominal, lastPower: ac
        ))
        // Non-nominal thermal always runs.
        #expect(HardwareGuard.shouldReconcile(
            hasCheckedOnce: true, thermal: .fair, power: ac,
            lastPausedCount: 0, lastThermal: .nominal, lastPower: ac
        ))
        // On battery runs (for heavy processes & charge thresholds).
        #expect(HardwareGuard.shouldReconcile(
            hasCheckedOnce: true, thermal: .nominal, power: battery,
            lastPausedCount: 0, lastThermal: .nominal, lastPower: ac
        ))
        // Transition from battery back to AC runs to clear state.
        #expect(HardwareGuard.shouldReconcile(
            hasCheckedOnce: true, thermal: .nominal, power: ac,
            lastPausedCount: 0, lastThermal: .nominal, lastPower: battery
        ))
        // Transition from elevated thermal back to nominal runs.
        #expect(HardwareGuard.shouldReconcile(
            hasCheckedOnce: true, thermal: .nominal, power: ac,
            lastPausedCount: 0, lastThermal: .serious, lastPower: ac
        ))
        // Active paused processes always reconcile until resumed.
        #expect(HardwareGuard.shouldReconcile(
            hasCheckedOnce: true, thermal: .nominal, power: ac,
            lastPausedCount: 2, lastThermal: .nominal, lastPower: ac
        ))
    }

    @Test func releasePlanPinsBothBuildsToThePreviewedCommit() throws {
        let data = Data(#"{"commit":"abc123","details":"Test: mac/Sjel"}"#.utf8)
        let plan = try JSONDecoder().decode(AppUpdateChecker.ReleasePlan.self, from: data)
        #expect(plan.arguments(for: "--build") == ["--build", "--expect", "abc123"])
        #expect(plan.arguments(for: "--phone") == ["--phone", "--expect", "abc123"])
    }

    @Test @MainActor func releasePreviewDrawsLongPlansWithoutExpandingTheWindow() throws {
        let details = String(repeating: "Run checks: shell/release, shell/affected\n", count: 60)
        let plan = AppUpdateChecker.ReleasePlan(commit: "abc123", details: details)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let alert = plan.alert(relaunch: true)
            alert.window.appearance = NSAppearance(named: appearance)
            alert.layout()
            let scroll = try #require(alert.accessoryView as? NSScrollView)
            let text = try #require(scroll.documentView as? NSTextView)
            #expect(text.string == details)
            #expect(!text.isEditable)
            #expect(alert.buttons.last?.title == "Cancel")
            let image = try #require(scroll.bitmapImageRepForCachingDisplay(in: scroll.bounds))
            scroll.cacheDisplay(in: scroll.bounds, to: image)
            #expect(image.pixelsWide > 0 && image.pixelsHigh > 0)
            #expect(text.bounds.height > scroll.contentSize.height)
        }
    }

    @Test func appUpdateCheckerFingerprintDetectsGitAndReceiptChanges() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "updater-fp-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let refs = root.appending(path: ".git/refs/heads")
        let build = root.appending(path: "mac/Sjel/.build")
        try FileManager.default.createDirectory(at: refs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        let mainRef = refs.appending(path: "main")
        let receipt = build.appending(path: "built-app")
        try "aaa111\n".write(to: mainRef, atomically: true, encoding: .utf8)

        let macDir = root.appending(path: "mac/Sjel")
        let first = AppUpdateChecker.readFingerprint(repoRoot: root, releaseMacProject: macDir)
        let second = AppUpdateChecker.readFingerprint(repoRoot: root, releaseMacProject: macDir)
        #expect(first == second)

        try "bbb222\n".write(to: mainRef, atomically: true, encoding: .utf8)
        let afterCommit = AppUpdateChecker.readFingerprint(repoRoot: root, releaseMacProject: macDir)
        #expect(afterCommit != first)

        try "\(UUID().uuidString)\n/tmp/Sjel.app\n".write(to: receipt, atomically: true, encoding: .utf8)
        let afterReceipt = AppUpdateChecker.readFingerprint(repoRoot: root, releaseMacProject: macDir)
        #expect(afterReceipt != afterCommit)
    }

    @Test @MainActor func financeTabRefreshLoadsOnlyActiveTabFeeds() async throws {
        let worth = try NetWorth.decode(FinanceNetWorthTests.netWorthJSON)
        let plan = try SalePlan.decode(FinanceNetWorthTests.planJSON)
        let overview = try FinanceOverview.decode(FinanceOverviewTests.full)
        let tax = try TaxYear.decode(FinanceTaxRiskTests.taxJSON)
        let risk = try PortfolioRisk.decode(FinanceTaxRiskTests.riskJSON)
        let counts = OSAllocatedUnfairLock(initialState: [String: Int]())
        @Sendable nonisolated func count(_ name: String) { counts.withLock { $0[name, default: 0] += 1 } }

        let store = FinanceStore(
            overview: .init { count("overview"); return .success(overview) },
            netWorth: .init { count("netWorth"); return .success(worth) },
            taxYear: .init { count("taxYear"); return .success(tax) },
            risk: .init { count("risk"); return .success(risk) },
            plan: .init { count("plan"); return .failure(.toolMissing) },
            guide: .init { count("guide"); return .failure(.toolMissing) },
            flows: .init { count("flows"); return .failure(.toolMissing) },
            loadPlan: { _ in count("salePlan"); return .success(plan) }
        )

        // Opening Spending runs only overview + flows.
        await store.refreshIfOld(for: .spending)
        let afterSpending = counts.withLock { $0 }
        #expect(afterSpending["overview"] == 1)
        #expect(afterSpending["flows"] == 1)
        #expect(afterSpending["netWorth"] == nil)
        #expect(afterSpending["taxYear"] == nil)
        #expect(afterSpending["risk"] == nil)
        #expect(afterSpending["plan"] == nil)
        #expect(afterSpending["guide"] == nil)
        #expect(afterSpending["salePlan"] == nil)

        // Switching to Accounts loads netWorth + plan, reuses fresh overview, and skips salePlan.
        await store.refreshIfOld(for: .accounts)
        let afterAccounts = counts.withLock { $0 }
        #expect(afterAccounts["overview"] == 1)
        #expect(afterAccounts["netWorth"] == 1)
        #expect(afterAccounts["plan"] == 1)
        #expect(afterAccounts["salePlan"] == nil)

        // Switching to Taxes loads taxYear and salePlan while reusing fresh netWorth.
        await store.refreshIfOld(for: .taxes)
        let afterTaxes = counts.withLock { $0 }
        #expect(afterTaxes["taxYear"] == 1)
        #expect(afterTaxes["netWorth"] == 1)
        #expect(afterTaxes["salePlan"] == 1)
    }

    @Test func securityDecisionsSinglePassParityAndCache() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sec-single-pass-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let fixture = try String(contentsOf: TestPaths.repo.appending(path: "security/fixtures/decisions-v2.json"), encoding: .utf8)
        let fresh = fixture.replacingOccurrences(of: "1767225600", with: String(Int(Date.now.timeIntervalSince1970)))
        let decisionsURL = folder.appending(path: SecurityDigestSummary.fileName)
        let scanURL = folder.appending(path: "scan.json")
        try Data(fresh.utf8).write(to: decisionsURL)
        try Data(#"{"scanned":"now","errors":[],"generation":"fixture"}"#.utf8).write(to: scanURL)

        let loaded = SecurityDecisions.load(folder: folder)
        let preview = SecurityDecisions.loadProjectPreview(folder: folder, scan: try #require(loaded.scan))
        let legacy = SecurityDecisions(scan: loaded.scan, projects: preview, autopilot: nil)
        #expect(loaded.badge == legacy.badge && loaded.count == legacy.count)
        #expect(loaded.triage.manual.map(\.id) == legacy.triage.manual.map(\.id))
        #expect(loaded.triage.waitingUpstream.map(\.id) == legacy.triage.waitingUpstream.map(\.id))
        #expect(loaded.triage.automatic == legacy.triage.automatic && loaded.triage.reportOnly == legacy.triage.reportOnly)
        #expect(loaded.projectGroups == legacy.projectGroups)

        let cached1 = SecurityDecisions.loadCached(folder: folder, maxAge: 60)
        let cached2 = SecurityDecisions.loadCached(folder: folder, maxAge: 60)
        #expect(cached1.badge == loaded.badge && cached2.badge == loaded.badge)

        // Modifying a file invalidates the stamp immediately.
        try Data(#"{"scanned":"now","errors":["scan gap"],"generation":"fixture"}"#.utf8).write(to: scanURL)
        let invalidated = SecurityDecisions.loadCached(folder: folder, maxAge: 60)
        #expect(invalidated.issue == "scan gap")
    }

    @Test func roomGeometrySinglePassDecodesSummaryAndGeometry() throws {
        let json = """
        {
          "walls": [
            {"dimensions": [4.0, 2.5, 0.1], "transform": [1,0,0,0, 0,1,0,0, 0,0,1,0, 0,1.25,-1.5,1]},
            {"dimensions": [4.0, 2.5, 0.1], "transform": [1,0,0,0, 0,1,0,0, 0,0,1,0, 0,1.25,1.5,1]}
          ],
          "doors": [
            {"dimensions": [0.9, 2.1, 0.1], "transform": [1,0,0,0, 0,1,0,0, 0,0,1,0, -1.0,1.05,1.5,1]}
          ],
          "windows": [
            {"dimensions": [1.2, 1.2, 0.1], "transform": [1,0,0,0, 0,1,0,0, 0,0,1,0, 0.5,1.2,-1.5,1]}
          ],
          "objects": [
            {"identifier": "obj-1", "dimensions": [1.0, 0.7, 0.6], "transform": [1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0.35,0,1]}
          ]
        }
        """
        let data = Data(json.utf8)
        let decoded = RoomGeometry.decodeSummaryAndGeometry(from: data)
        let expectedSummary = try JSONDecoder().decode(RoomSummary.self, from: data)
        #expect(decoded.summary == expectedSummary)
        #expect(decoded.geometry?.widthCM == 400 && decoded.geometry?.depthCM == 300)
        #expect(decoded.geometry?.wallCount == 2 && decoded.geometry?.doorCount == 1)
        #expect(decoded.geometry?.detectedObjects["obj-1"] != nil)
    }

    @Test func splatLoadAppliesToneCorrectionOffMainActor() async throws {
        let splat = FixtureSplat(position: [1, 2, 3], color: [0.5, 0.25, 0.75], rest: (0..<9).map { Float($0) * 0.05 })
        let data = SplatFixture.ply([splat])
        let url = FileManager.default.temporaryDirectory.appending(path: "splat-tone-\(UUID()).ply")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)

        let raw = try SplatPLY.parse(data)
        #expect(!raw.isToneCorrected)

        let loaded = try await SplatPLY.load(url)
        #expect(loaded.isToneCorrected)
        #expect(loaded.count == raw.count && loaded.degree == raw.degree)

        var expected = raw.values
        expected.withUnsafeMutableBufferPointer { buf in
            SplatPLY.correctTone(buf, count: raw.count, floatsPerSplat: raw.floatsPerSplat)
        }
        #expect(loaded.values.count == expected.count)
        for (a, b) in zip(loaded.values, expected) {
            #expect(abs(a - b) < 1e-6)
        }
    }

    /// Accounts starts the net worth run. Taxes opens before it ends and still gets its sale plan.
    @Test @MainActor func taxesGetsItsSalePlanFromARunThatAnotherTabStarted() async throws {
        let worth = try NetWorth.decode(FinanceNetWorthTests.netWorthJSON)
        let plan = try SalePlan.decode(FinanceNetWorthTests.planJSON)
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        let store = FinanceStore(
            overview: .init { .failure(.toolMissing) },
            netWorth: .init {
                start.yield()
                for await _ in released { break }
                return .success(worth)
            },
            taxYear: .init { .failure(.toolMissing) },
            risk: .init { .failure(.toolMissing) },
            plan: .init { .failure(.toolMissing) },
            guide: .init { .failure(.toolMissing) },
            flows: .init { .failure(.toolMissing) },
            loadPlan: { _ in .success(plan) }
        )
        let accounts = Task { await store.refreshIfOld(for: .accounts) }
        for await _ in started { break }
        await store.refreshIfOld(for: .taxes)
        #expect(store.salePlan == nil)
        release.yield()
        await accounts.value
        #expect(store.salePlan?.value != nil)
    }

    /// The parallel walk runs on threads without a current task.
    @Test func cancelStopsEveryStorageWalk() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "storage-cancel-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let locations = try (0..<64).map { index in
            let folder = root.appending(path: "\(index)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 100_000).write(to: folder.appending(path: "file"))
            return StorageLocation(name: "\(index)", owner: "Fixture", kind: .appData, url: folder, guidance: "")
        }
        #expect(StorageScanner.measure(locations).allSatisfy { ($0.bytes ?? 0) >= 100_000 })
        let cancelled = Task {
            while !Task.isCancelled { await Task.yield() }
            return StorageScanner.measure(locations)
        }
        cancelled.cancel()
        let items = await cancelled.value
        #expect(items.count == 64 && items.allSatisfy { ($0.bytes ?? 0) < 100_000 })
    }
}
