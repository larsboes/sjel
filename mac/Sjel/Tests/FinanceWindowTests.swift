import AppKit
import SwiftUI
import Testing
@testable import Sjel

@MainActor struct FinanceWindowTests {
    /// The window takes its minimum width from its content, so content with a fixed width widens it.
    @Test(arguments: FinanceTab.allCases) static func aTabKeepsTheWindowWidth(tab: FinanceTab) async throws {
        let store = try FinanceFixtures.store()
        await store.refresh()
        let suite = "finance-window-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(tab.rawValue, forKey: FinanceTab.storageKey)
        let finance = FinanceView(store: store, defaults: defaults)
        let controller = NSHostingController(rootView: NavigationSplitView {
            List { Text("Sidebar") }.navigationSplitViewColumnWidth(min: 220, ideal: 230, max: 280)
        } detail: { finance })
        controller.sizingOptions = [.minSize]
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for width in [1130, 780] as [CGFloat] {
            window.setContentSize(NSSize(width: width, height: 790))
            // The sidebar moves at first, for longer on a slow Mac. Content that is too wide never lets the width settle here.
            var settled = 0
            for _ in 0..<50 where settled < 5 {
                try await Task.sleep(for: .milliseconds(80))
                window.contentView?.layoutSubtreeIfNeeded()
                settled = window.contentLayoutRect.width == width ? settled + 1 : 0
            }
            #expect(settled == 5, "\(tab.rawValue): \(window.contentLayoutRect.width) instead of \(width)")
        }
    }
}
