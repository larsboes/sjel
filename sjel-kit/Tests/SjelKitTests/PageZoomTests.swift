import Testing
@testable import SjelKit
#if os(macOS)
import AppKit
import SwiftUI
import WebKit
#endif

@MainActor struct PageZoomTests {
    @Test func theLevelsEndAtBothSides() {
        #expect(SjelPageZoom.next(after: 1, larger: true) == 1.1)
        #expect(SjelPageZoom.next(after: 1, larger: false) == 0.85)
        #expect(SjelPageZoom.next(after: 1.5, larger: true) == 1.5)
        #expect(SjelPageZoom.next(after: 0.75, larger: false) == 0.75)
        // A saved value that is no level goes to the nearest one on that side.
        #expect(SjelPageZoom.next(after: 1.2, larger: true) == 1.25)
        #expect(SjelPageZoom.next(after: 9, larger: false) == 1.5)
    }

    #if os(macOS)
    /// The page gets less room at a larger size, so it lays out again and stays inside the window.
    @Test(arguments: [0.75, 1, 1.5]) func aNativePageFillsTheSameWindow(zoom: Double) {
        var room = CGSize.zero
        let page = GeometryReader { geometry in Color.clear.onAppear { room = geometry.size } }
        let view = NSHostingView(rootView: page.sjelPageZoom().environment(\.sjelPageZoom, zoom).frame(width: 600, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        #expect(abs(room.width - 600 / zoom) < 0.5 && abs(room.height - 300 / zoom) < 0.5)
    }

    /// SwiftUI hides its web view, so this fails when a new macOS builds it another way.
    @Test func aWebPageTakesTheZoom() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = NSHostingView(rootView: WebView(WebPage()).webZoom(1.25))
        window.contentView?.layoutSubtreeIfNeeded()
        func page(in view: NSView) -> WKWebView? { (view as? WKWebView) ?? view.subviews.lazy.compactMap(page(in:)).first }
        let end = ContinuousClock.now + .seconds(5)
        while try #require(window.contentView.flatMap(page(in:))).pageZoom != 1.25, .now < end { try await Task.sleep(for: .milliseconds(20)) }
        #expect(window.contentView.flatMap(page(in:))?.pageZoom == 1.25)
    }
    #endif
}
