import SwiftUI

/// The size of a page: ⌘+ and ⌘− on the Mac. The levels are those of a browser. A larger one makes the smallest window wider than many screens.
public enum SjelPageZoom {
    public static let levels: [Double] = [0.75, 0.85, 1, 1.1, 1.25, 1.5]

    /// The next larger or smaller level. The first and the last one stay.
    public static func next(after zoom: Double, larger: Bool) -> Double {
        let near = 0.001
        return larger ? levels.first { $0 > zoom + near } ?? levels[levels.count - 1] : levels.last { $0 < zoom - near } ?? levels[0]
    }
}

public extension EnvironmentValues {
    /// The zoom that the owner chose. A page of the web app and `sjelPageZoom` read it.
    @Entry var sjelPageZoom = 1.0
}

#if os(macOS)
import WebKit

public extension View {
    /// Lays a native page out for a smaller or larger window and scales it to the real one. macOS has no text size for a whole app.
    /// AppKit lays out an inspector and does not know the scale. Zoom the page and its inspector there, each on its own, and pass false around them.
    func sjelPageZoom(_ zooms: Bool = true) -> some View { modifier(PageZoom(zooms: zooms)) }

    /// Sets the zoom of the web page in this view.
    func webZoom(_ zoom: Double) -> some View { background { WebZoom(zoom: zoom) } }
}

private struct PageZoom: ViewModifier {
    let zooms: Bool
    @Environment(\.sjelPageZoom) private var chosen
    /// The room under the sidebar and the toolbar.
    @State private var covered = EdgeInsets()

    func body(content: Content) -> some View {
        let zoom = zooms ? chosen : 1
        // SwiftUI hands these insets on without the scale. So the page fills the whole area and gets them again in its own size.
        return ZoomLayout(zoom: zoom, covered: covered) {
            content.safeAreaPadding(covered / zoom).scaleEffect(zoom, anchor: .topLeading)
        }
        .ignoresSafeArea()
        .background { Color.clear.onGeometryChange(for: EdgeInsets.self, of: \.safeAreaInsets) { covered = $0 } }
    }
}

private func / (insets: EdgeInsets, zoom: Double) -> EdgeInsets {
    EdgeInsets(top: insets.top / zoom, leading: insets.leading / zoom, bottom: insets.bottom / zoom, trailing: insets.trailing / zoom)
}

private struct ZoomLayout: Layout {
    let zoom: Double
    let covered: EdgeInsets

    /// The page fills its area. Its own size counts only when the window asks for the smallest one, without the insets that the area adds itself.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        func asks(_ length: CGFloat?) -> Bool { length.map { $0 <= 0 } ?? true }
        guard asks(proposal.width) || asks(proposal.height) else { return proposal.replacingUnspecifiedDimensions() }
        let size = subviews.first?.sizeThatFits(inner(proposal)) ?? .zero
        return CGSize(
            width: asks(proposal.width) ? max(size.width * zoom - covered.leading - covered.trailing, 0) : proposal.width!,
            height: asks(proposal.height) ? max(size.height * zoom - covered.top - covered.bottom, 0) : proposal.height!
        )
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: inner(ProposedViewSize(bounds.size)))
    }

    private func inner(_ size: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: size.width.map { $0 / zoom }, height: size.height.map { $0 / zoom })
    }
}

/// SwiftUI's `WebView` has no zoom for a whole page. The `WKWebView` inside it does.
private struct WebZoom: NSViewRepresentable {
    let zoom: Double

    func makeNSView(context _: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context _: Context) {
        view.zoom = zoom
        view.apply()
    }

    final class Probe: NSView {
        var zoom = 1.0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        /// After this update, because the page can join the window after this view.
        func apply() {
            Task { @MainActor [weak self] in
                guard let self, let page = self.page, page.pageZoom != zoom else { return }
                page.pageZoom = zoom
            }
        }

        /// The web view in the nearest common parent.
        private var page: WKWebView? {
            var parent = superview
            while let view = parent {
                if let page = Self.page(in: view) { return page }
                parent = view.superview
            }
            return nil
        }

        private static func page(in view: NSView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap(page(in:)).first
        }
    }
}
#endif
