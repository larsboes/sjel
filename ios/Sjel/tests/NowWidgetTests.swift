import SjelKit
import SwiftUI
import WidgetKit
import XCTest

@MainActor
final class NowWidgetTests: XCTestCase {
    /// Draws each size and state. With `SJEL_SNAPSHOT_DIR`, the pictures go there.
    func testTheWidgetsDrawInEachSize() throws {
        // The real time, because the system counts down to a real date.
        let now = Date.now
        var event = NowMoment.sample(now: now)
        event.title = "Design review with the long name"
        var quiet = event, old = event, urgent = event, unknown = event
        (quiet.title, quiet.kind, quiet.symbol, quiet.start, quiet.isPrivate) = ("Nothing left today", "Today", "checkmark.circle", nil, false)
        (quiet.detail, quiet.following, quiet.needs, quiet.needsCount) = ("No events, journeys or tasks", [], [], 0)
        old.savedAt = now.addingTimeInterval(-4 * 3600)
        urgent.needs = [.init(id: "a", kind: .decision, title: "A key of own/app is public", detail: "", urgent: true)]
        (unknown.title, unknown.kind, unknown.symbol, unknown.start, unknown.isPrivate) = ("Day not loaded", "Today", "questionmark.circle", nil, false)
        (unknown.isUnknown, unknown.following, unknown.needs, unknown.needsCount, unknown.needsProblem) = (true, [], [], 0, "No connection")
        let states = ["event": event, "quiet": quiet, "old": old, "urgent": urgent, "unknown": unknown]
        let sizes: [(String, WidgetFamily, CGSize)] = [
            ("small", .systemSmall, CGSize(width: 170, height: 170)), ("medium", .systemMedium, CGSize(width: 364, height: 170)),
            ("rectangular", .accessoryRectangular, CGSize(width: 172, height: 76)), ("circular", .accessoryCircular, CGSize(width: 76, height: 76)),
        ]
        func draw(_ name: String, _ size: CGSize, _ scheme: ColorScheme, _ view: some View) throws {
            let pad: CGFloat = size.height < 100 ? 2 : 16
            let renderer = ImageRenderer(content: view.padding(pad).frame(width: size.width, height: size.height)
                .background { SjelWidgetBackdrop(accent: .teal) }.environment(\.colorScheme, scheme))
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.uiImage)
            XCTAssertEqual(image.size, size)
            if let folder = ProcessInfo.processInfo.environment["SJEL_SNAPSHOT_DIR"] {
                try image.pngData()?.write(to: URL(filePath: folder).appending(path: "\(name)-\(scheme == .dark ? "dark" : "light").png"))
            }
        }
        for (state, moment) in states {
            for scheme in [ColorScheme.light, .dark] {
                for (name, family, size) in sizes {
                    if family != .accessoryCircular { try draw("now-\(name)-\(state)", size, scheme, NowWidgetView(moment, testFamily: family)) }
                    if family == .systemSmall || family == .accessoryCircular {
                        try draw("needs-\(name)-\(state)", size, scheme, NeedsWidgetView(moment, testFamily: family))
                    }
                }
            }
        }
    }
}
