import SwiftUI
import WebKit

/// Any page of the web app inside the Swift apps. The page hides its own menu there, because the app has one.
/// `web/README.md#pages-in-the-apps` owns the contract. For a page that must open without a connection, see `HomelabMapScreen`.
public struct SjelWebScreen: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: SjelWebModel
    @State private var attempt = 0

    /// - Parameters:
    ///   - server: the address of the web app.
    ///   - path: the page, such as `rooms`.
    public init(server: URL, path: String) {
        _model = State(initialValue: SjelWebModel(server: server, path: path))
    }

    public var body: some View {
        WebView(model.page)
            .opacity(model.state == .shown ? 1 : 0)
            .overlay {
                switch model.state {
                case .loading: ProgressView()
                case .shown: EmptyView()
                case .problem(let problem):
                    ContentUnavailableView {
                        Label(problem.title, systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(problem.advice)
                    } actions: {
                        Button("Try Again") { attempt += 1 }.buttonStyle(.sjelProminent)
                    }
                    .accessibilityIdentifier("sjel.web.problem")
                }
            }
            .task(id: attempt) {
                model.openOutside = { openURL($0) }
                await model.run()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, case .problem = model.state { attempt += 1 }
            }
            #if os(macOS)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button("Back", systemImage: "chevron.left") { model.goBack() }
                        .disabled(model.page.backForwardList.backList.isEmpty)
                }
            }
            #endif
            .accessibilityIdentifier("sjel.web")
    }
}

/// Loads the page, follows its links and says what went wrong.
@MainActor @Observable final class SjelWebModel {
    enum State: Equatable { case loading, shown, problem(Problem) }

    enum Problem: Equatable {
        /// No answer, or the proxy of the node answers without the app behind it.
        case away
        /// This device or its Tailscale login may not open the app.
        case refused
        case status(Int)

        init?(status: Int) {
            switch status {
            case ..<400: return nil
            case 401, 403: self = .refused
            case 502...504: self = .away
            default: self = .status(status)
            }
        }

        var title: String {
            switch self {
            case .away: "Homelab Not Reachable"
            case .refused: "No Access"
            case .status: "Page Not Available"
            }
        }

        var advice: String {
            switch self {
            case .away: "Check that Tailscale is connected on this device."
            case .refused: "Sign in to Tailscale with the account that may open Sjel."
            case .status(let code): "The web app answered with error \(code)."
            }
        }
    }

    /// Where a link of the page leads.
    enum Way: Equatable { case page, outside, nowhere }

    private(set) var state = State.loading
    @ObservationIgnored let page: WebPage
    @ObservationIgnored var openOutside: (URL) -> Void = { _ in }
    @ObservationIgnored private let server: URL
    /// The page to load again after a problem.
    @ObservationIgnored private var wanted: URL
    /// The answer that stopped the last load.
    @ObservationIgnored private var stopped: Problem?

    init(server: URL, path: String) {
        self.server = server
        wanted = server.appending(path: path)
        let configuration = WebPage.Configuration()
        // Before the first line of the page draws, so its menu never flashes.
        configuration.userContentController.addUserScript(
            WKUserScript(source: "document.documentElement.dataset.app = ''", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let links = Links()
        page = WebPage(configuration: configuration, navigationDecider: links)
        links.model = self
        #if DEBUG
        page.isInspectable = true
        #endif
    }

    /// Runs until the view goes, or until a problem that the owner has to see.
    func run() async {
        while !Task.isCancelled {
            state = .loading
            stopped = nil
            do {
                for try await event in page.load(URLRequest(url: wanted, timeoutInterval: 15)) where event == .finished { break }
                guard !Task.isCancelled else { return }
                state = .shown
                try await follow()
            } catch WebPage.NavigationError.webContentProcessTerminated {
                // iOS ends the process of a page in the background to free memory. Load it again.
                continue
            } catch {
                if !Task.isCancelled { state = .problem(stopped ?? .away) }
                return
            }
        }
    }

    /// Waits for a failure of a later page. A load that another one replaced, or that opened outside, is no failure.
    private func follow() async throws {
        while !Task.isCancelled {
            do {
                for try await _ in page.navigations {}
                return
            } catch WebPage.NavigationError.failedProvisionalNavigation(let error) where stopped == nil && Self.isHarmless(error) {
                continue
            }
        }
    }

    static func isHarmless(_ error: any Error) -> Bool {
        let error = error as NSError
        // 102 is WebKit's "frame load interrupted by a policy change", which has no public name.
        return (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) || (error.domain == "WebKitErrorDomain" && error.code == 102)
    }

    func goBack() {
        if let item = page.backForwardList.backList.last { page.load(item) }
    }

    /// Only pages of the web app open here. Another site opens in the browser, and only after a tap.
    static func way(to url: URL, from server: URL, tapped: Bool) -> Way {
        if url.scheme == server.scheme, url.host() == server.host(), url.port == server.port { return .page }
        return tapped && ["https", "http", "mailto", "tel", SjelRoute.scheme].contains(url.scheme?.lowercased()) ? .outside : .nowhere
    }

    private final class Links: WebPage.NavigationDeciding {
        weak var model: SjelWebModel?

        func decidePolicy(for action: WebPage.NavigationAction, preferences _: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
            guard let model, let url = action.request.url else { return .cancel }
            // The policy of the web app decides about frames inside its pages.
            if action.target?.isMainFrame == false { return .allow }
            switch SjelWebModel.way(to: url, from: model.server, tapped: action.navigationType == .linkActivated) {
            case .page:
                // A link for a new window has no target. There is one window here.
                if action.target == nil {
                    model.page.load(url)
                    return .cancel
                }
                model.wanted = url
                return .allow
            case .outside:
                model.openOutside(url)
                return .cancel
            case .nowhere:
                return .cancel
            }
        }

        func decidePolicy(for response: WebPage.NavigationResponse) async -> WKNavigationResponsePolicy {
            guard let answer = response.response as? HTTPURLResponse, let problem = Problem(status: answer.statusCode) else { return .allow }
            model?.stopped = problem
            return .cancel
        }
    }
}
