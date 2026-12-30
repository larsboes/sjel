import AppKit
import Foundation
import SjelKit
import SoundscapeKit
import SwiftUI
import Testing
@testable import Sjel

/// Draws Today from synthetic facts, without its loaders. Set `TEST_RUNNER_SJEL_SNAPSHOT_DIR` for
/// `xcodebuild` to keep the images as PNG files.
@MainActor
struct TodaySnapshotTests {
    @Test static func drawsBothLayoutsInBothAppearances() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "today-snapshot-\(UUID())")
        let suite = "today-snapshot-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let player = SoundscapePlayer(
            presetStore: .init(fileURL: folder.appending(path: "presets.json")),
            sharedStore: .init(fileURL: folder.appending(path: "shared.json")),
            profileStore: .init(fileURL: folder.appending(path: "profile.json")), defaults: defaults
        )
        let sleep = SleepCycleController(logStore: .init(fileURL: folder.appending(path: "nights.json")), defaults: defaults)
        let overview = try FinanceOverview.decode(FinanceOverviewTests.full)
        let finance = FinanceOverviewStore { .success(overview) }
        await finance.refresh()

        for (name, now, fixture) in [("busy", busyNow, busy), ("evening", eveningNow, evening)] {
            let moments = MomentComposer.compose(context(fixture, now: now))
            for scheme in schemes {
                var sizes: Set<CGFloat> = []
                // 890 is the page width in the default window, beside the sidebar.
                for (layout, width) in [("wide", CGFloat(1200)), ("default", 890), ("narrow", 620)] {
                    let page = TodayDashboardView(fixture: fixture, soundscape: player, sleep: sleep, finance: finance)
                        .page(moments, columns: TodayColumns.count(width: width))
                        .environment(SjelNavigator())
                    let image = try #require(render(page, width: width, scheme: scheme))
                    let label = "\(name)-\(layout)-\(scheme == .dark ? "dark" : "light")"
                    #expect(colors(in: image) > 20, "\(label) is blank")
                    sizes.insert(CGFloat(image.pixelsHigh))
                    try save(image, as: label)
                    if layout == "default" {
                        let height = image.size.height
                        #expect(height <= 730, "\(label) needs \(height) points, so Today would scroll")
                    }
                }
                #expect(sizes.count == 3, "narrow Today stacks its cards")
            }
        }
    }

    @Test static func theFinanceCardOpensTheFinanceSection() throws {
        let suite = "today-finance-\(UUID())"
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let player = SoundscapePlayer(
            presetStore: .init(fileURL: folder.appending(path: "presets.json")),
            sharedStore: .init(fileURL: folder.appending(path: "shared.json")),
            profileStore: .init(fileURL: folder.appending(path: "profile.json")), defaults: defaults
        )
        let sleep = SleepCycleController(logStore: .init(fileURL: folder.appending(path: "nights.json")), defaults: defaults)
        var opened: SjelTool?
        let today = TodayDashboardView(fixture: TodayFixture(), soundscape: player, sleep: sleep,
                                       finance: FinanceOverviewStore { .failure(.toolMissing) }, onSelectTool: { opened = $0 })
        today.openFinance()
        #expect(opened == .finance)
    }

    @Test static func theLeadTitleCountsDownOnlyWhenItIsSoon() {
        let now = busyNow
        func title(_ minutes: Double) -> String { TodayDashboardView.leadTitle("Departs", at: now.addingTimeInterval(minutes * 60), now: now) }
        #expect(title(40).hasPrefix("Departs in 40 min, "))
        #expect(title(0.5).hasPrefix("Departs in 1 min, "))
        #expect(!title(180).contains("min"))
        #expect(title(-5).hasPrefix("Due "))
    }

    @Test static func triesOnlyDistinctTaskListsBeforeScrolling() {
        for open in 0...15 {
            let limits = TodayDashboardView.taskLimits(open: open, expanded: false)
            let previous = [12, 9, 6, 3].map { min($0, open) }
            #expect(limits.map { min($0, open) } == Set(previous).sorted(by: >))
            #expect(TodayDashboardView.taskLimits(open: open, expanded: true) == [Int.max])
        }
    }

    @Test static func fillsTheShortestColumnFirst() {
        let cards = [("a", 5), ("b", 2), ("c", 2), ("d", 2)].map { name, rows in TodayCard(name, rows: rows) { Text(name) } }
        #expect(TodayColumns.fill(cards, columns: 2).map { $0.map(\.id) } == [["a"], ["b", "c", "d"]])
        #expect(TodayColumns.fill(cards, columns: 1).map { $0.map(\.id) } == [["a", "b", "c", "d"]])
        #expect(TodayColumns.fill([], columns: 3).isEmpty)
    }

    /// Compares the translucent gradient edge with the opaque border in both appearances.
    @Test static func drawsCardEdgeComparison() throws {
        func samplePanel(title: String, opacity: Double) -> some View {
            VStack(alignment: .leading, spacing: SjelSpacing.s) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SjelText.secondary)
                TodayPanel("Next trip", systemImage: "tram.fill", count: 2, open: {}) {
                    Text("08:15").font(.caption.monospacedDigit()).foregroundStyle(SjelText.secondary)
                } content: {
                    VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                        Text("ICE 522 · Bonn Hbf → Berlin Hbf")
                            .font(.body.weight(.medium))
                        Text("Platform 3 · Coach 24, Seat 61")
                            .font(.subheadline)
                            .foregroundStyle(SjelText.secondary)
                    }
                }
                .environment(\.sjelCardOpacity, opacity)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        for scheme in [ColorScheme.light, .dark] {
            let label = scheme == .dark ? "card-edge-dark" : "card-edge-light"
            let bgColors: [Color] = scheme == .dark
                ? [Color(red: 0.05, green: 0.16, blue: 0.20), Color(red: 0.09, green: 0.11, blue: 0.18)]
                : [Color(red: 0.78, green: 0.90, blue: 0.92), Color(red: 0.88, green: 0.86, blue: 0.94)]
            let comparison = HStack(alignment: .top, spacing: SjelSpacing.l) {
                samplePanel(title: "Translucent", opacity: 0.58)
                samplePanel(title: "Opaque", opacity: 1)
            }
            .padding(SjelSpacing.xl)
            .background(LinearGradient(colors: bgColors, startPoint: .topLeading, endPoint: .bottomTrailing))
            let image = try #require(render(comparison, width: 840, scheme: scheme))
            #expect(colors(in: image) > 20, "\(label) is blank")
            try save(image, as: label)
        }
    }

    // MARK: - Synthetic facts

    private static let day = Calendar.current.startOfDay(for: .now)
    private static let busyNow = day.addingTimeInterval(9 * 3600)
    private static let eveningNow = day.addingTimeInterval(21.5 * 3600)

    /// A departure within the hour, urgent decisions, an event with a place, overdue tasks and stale accounts.
    private static var busy: TodayFixture {
        var facts = DecisionQueue.Facts()
        facts.securityCount = 2
        facts.securityUrgent = true
        facts.securityFirstTitle = "Rotate the leaked key in sample-project"
        facts.coverageIssue = "2 folders were not scanned"
        return TodayFixture(
            queueFacts: facts,
            trip: .init(id: "sample", mode: .train, tripName: "Sample trip", noteRelativePath: "Sample.md", code: "ICE 100",
                        origin: "Alpha", destination: "Beta", departs: busyNow.addingTimeInterval(40 * 60), arrives: busyNow.addingTimeInterval(3 * 3600), coachSeat: "Coach 7 Seat 42"),
            agenda: [
                .init(title: "Design workshop", location: "Example Street 1", startDate: day.addingTimeInterval(14 * 3600)),
                .init(title: "Call with the sample team", location: "", startDate: day.addingTimeInterval(16 * 3600)),
                .init(title: "Dentist", location: "Example Square 2", startDate: day.addingTimeInterval(33 * 3600)),
            ],
            allDay: ["City festival"],
            tasks: [
                task("Send the signed form", "Housing", priority: 1, due: -2, doing: true),
                task("Write the outline for the talk about local-first tools", "Speaking", priority: 1, due: 0),
                task("Compare two standing desks", "Office", priority: 2, due: 6),
                task("Sort the scans", "Archive", priority: 3),
            ],
            reminders: [TodayReminder(id: "r1", title: "Water the plants", list: "Home", due: day.addingTimeInterval(18 * 3600))],
            musicBatch: MusicBatch(batchTotal: 12, batchPlaylist: "Sample playlist", requested: 5, current: nil,
                                   message: "Connect the VPN.", status: "blocked", pid: nil),
            musicPhase: .attention("Connect the VPN."),
            health: HealthSleepSummary(lastSleepHours: 5.2, recentSleepHours: [5.2, 7.4, 7.8], updatedAt: .now)
        )
    }

    /// Nothing urgent after `MomentComposer.windDownHour`.
    private static var evening: TodayFixture {
        func background(_ id: String, _ status: String, _ message: String = "") -> Sjel.BackgroundTask {
            BackgroundTask(id: id, title: "Sample \(id)", status: status, pid: nil, done: 12.4, total: 70.1, unit: "GB",
                           message: message, finishedAt: Date.now.timeIntervalSince1970)
        }
        return TodayFixture(tasks: [task("Sort the scans", "Archive", priority: 3)],
                            backgroundTasks: [background("copy", "running"), background("check", "failed", "The drive is not connected."),
                                              background("scan", "done", "No problems found.")])
    }

    private static func task(_ title: String, _ project: String, priority: Int, due: Int? = nil, doing: Bool = false) -> TodayTask {
        TodayTask(title: title, project: project, url: URL(filePath: "/sample/\(title).md"), relativePath: "\(title).md",
                  priority: priority, due: due.map { day.addingTimeInterval(Double($0) * 86400) }, doing: doing)
    }

    private static func context(_ fixture: TodayFixture, now: Date) -> MomentContext {
        let items = DecisionQueue.daily(DecisionQueue.items(fixture.queueFacts), snoozed: [])
        return MomentContext(
            now: now, place: .atMac,
            decisions: .init(count: items.reduce(0) { $0 + $1.count }, headline: items.first?.title ?? "",
                             urgent: items.contains(where: \.urgent), firstID: "sample"),
            nextEvent: fixture.agenda.first.map { .init(title: $0.title, start: $0.startDate, detail: $0.location) },
            nextDeparture: fixture.trip.map { .init(title: "\($0.origin) → \($0.destination)", start: $0.departs, detail: $0.code) },
            tasks: .init(open: fixture.tasks.count, overdue: fixture.tasks.count { ($0.due ?? .distantFuture) < day },
                         dueToday: 0, top: fixture.tasks.first?.title)
        )
    }

    // MARK: - Drawing

    /// An offscreen window, because `ImageRenderer` leaves out AppKit-backed controls such as menus.
    static func render(_ view: some View, width: CGFloat, scheme: ColorScheme) -> NSBitmapImageRep? {
        let host = NSHostingView(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true)
            .background(SjelSurface.canvas).environment(\.colorScheme, scheme).environment(\.sjelDrawsGlass, false))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: width, height: 100), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        let size = host.fittingSize
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        settle()
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }

    /// Lets SwiftUI finish its updates: returns when the main run loop had nothing to do twice in a row.
    /// A view with a running animation is never idle, so there is a limit.
    private static func settle() {
        let clock = ContinuousClock(), pause = 0.01
        let end = clock.now + .milliseconds(200)
        var idle = 0
        while idle < 2, clock.now < end {
            let start = clock.now
            RunLoop.main.run(mode: .default, before: .now.addingTimeInterval(pause))
            idle = clock.now - start >= .seconds(pause * 0.9) ? idle + 1 : 0
        }
    }

    /// Dark adds pictures to look at, but no other check.
    static var schemes: [ColorScheme] { keepsImages ? [.light, .dark] : [.light] }
    static var keepsImages: Bool { ProcessInfo.processInfo.environment["SJEL_SNAPSHOT_DIR"] != nil }

    /// Counts the raw pixel values of every seventh pixel in both directions.
    static func colors(in image: NSBitmapImageRep) -> Int {
        guard let data = image.bitmapData else { return 0 }
        let step = image.bitsPerPixel / 8
        var seen: Set<UInt64> = []
        for y in stride(from: 0, to: image.pixelsHigh, by: 7) {
            for x in stride(from: 0, to: image.pixelsWide, by: 7) {
                let pixel = data + y * image.bytesPerRow + x * step
                var value: UInt64 = 0
                for byte in 0..<min(step, 8) { value = value << 8 | UInt64(pixel[byte]) }
                seen.insert(value)
            }
        }
        return seen.count
    }

    static func save(_ image: NSBitmapImageRep, as name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["SJEL_SNAPSHOT_DIR"] else { return }
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try image.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
    }
}
