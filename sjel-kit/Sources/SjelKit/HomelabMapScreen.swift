import SwiftUI
import WebKit

/// The map as a web page: the answer of `GET /api/screens/map`, one file that needs no other. The app keeps it like any other answer,
/// so it opens without a connection, and a new version arrives without a release. `web/README.md#screens-in-the-apps` owns the contract.
public struct HomelabMapScreen: HomelabAnswer {
    public static let path = "api/screens/map", fileName = "map.html"
    public let html: String
    public let savedAt: Date

    public static func read(_ data: Data, askedAt: Date?) throws(HomelabFailure) -> Self {
        guard let html = String(data: data, encoding: .utf8), html.contains(#"<meta name="sjel-screen""#) else { throw .unreachable }
        // Another number means that the page and this app no longer agree on `show` and the links.
        guard html.contains(#"<meta name="sjel-screen" content="1">"#) else { throw .unsupported }
        return Self(html: html, savedAt: askedAt ?? .distantPast)
    }
}

/// Shows the page and hands it the map. The page reaches nothing but this data, and each of its links comes back to `open`.
public struct HomelabMapWebView: View {
    let screen: HomelabMapScreen
    let map: HomelabMap
    /// The ID of the node to open.
    let chosen: String?
    let failed: () -> Void
    @State private var page: WebPage
    /// The web engine can take seconds to start, and until then the page is white.
    @State private var ready = false

    /// - Parameters:
    ///   - open: gets the ID of a project or a technology that the owner opens.
    ///   - failed: the page did not start. The caller shows the native map.
    public init(screen: HomelabMapScreen, map: HomelabMap, chosen: String?, open: @escaping @MainActor (String) -> Void, failed: @escaping () -> Void) {
        (self.screen, self.map, self.chosen, self.failed) = (screen, map, chosen, failed)
        _page = State(initialValue: Self.page(open: open))
    }

    public var body: some View {
        WebView(page)
            .opacity(ready ? 1 : 0)
            .overlay { if !ready { ProgressView() } }
            .task(id: screen.html) {
                // iOS ends the process of a page in the background to free memory. Then it starts again.
                for _ in 0..<5 {
                    guard await Self.start(page, screen: screen, map: map, chosen: chosen) else { return Task.isCancelled ? () : failed() }
                    ready = true
                    do { for try await _ in page.navigations {} } catch {}
                    if Task.isCancelled { return }
                    ready = false
                }
                failed()
            }
            .onChange(of: map.savedAt) { Task { _ = try? await Self.show(map, at: nil, in: page) } }
            .onChange(of: chosen) { Task { _ = try? await Self.show(map, at: chosen, in: page) } }
            .accessibilityIdentifier("sjel.map.web")
    }

    static func page(open: @escaping @MainActor (String) -> Void) -> WebPage {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = .nonPersistent()
        let page = WebPage(configuration: configuration, navigationDecider: Links(open: open))
        #if DEBUG
        page.isInspectable = true
        #endif
        return page
    }

    /// Whether the page drew the map.
    static func start(_ page: WebPage, screen: HomelabMapScreen, map: HomelabMap, chosen: String?) async -> Bool {
        do {
            for try await event in page.load(html: screen.html) where event == .finished { break }
            return try await show(map, at: chosen, in: page) == map.nodes.count
        } catch { return false }
    }

    static func show(_ map: HomelabMap, at id: String?, in page: WebPage) async throws -> Int? {
        try await page.callJavaScript("return show(JSON.parse(data), id || null)", arguments: ["data": String(decoding: map.json, as: UTF8.self), "id": id ?? ""]) as? Int
    }

    private struct Links: WebPage.NavigationDeciding {
        let open: @MainActor (String) -> Void

        mutating func decidePolicy(for action: WebPage.NavigationAction, preferences _: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if url.scheme == "sjel-screen", let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value { open(id) }
            return url.scheme == "about" ? .allow : .cancel
        }
    }
}
