#if os(iOS)
import PhotosUI
#endif
import SwiftUI
import WebKit

/// One page of the web app as a screen of the Swift apps. The page leaves out the menu of the web app.
/// `web/README.md#single-web-screens` owns the contract. For a page that must open without a connection, see `HomelabMapScreen`.
public struct SjelWebScreen: View {
    /// The address of the web app. Nil in a test and on a device without the address.
    let server: URL?

    private let start: SjelWebModel.Start
    private let record: Binding<String?>
    private let onAway: (() -> Void)?

    /// An area. It opens again on the last page that belongs to it, until the app quits. `record` names one to choose there. The screen takes it and sets it to nil.
    /// `onAway` runs instead of the message when the homelab does not answer, for a page with a native stand-in.
    public init(server: URL?, area: SjelWebArea, record: Binding<String?> = .constant(nil), onAway: (() -> Void)? = nil) {
        self.server = server
        start = .area(area)
        self.record = record
        self.onAway = onAway
    }

    /// One record, such as a trip. It always opens that path.
    public init(server: URL?, record path: [String]) {
        self.server = server
        start = .record(path)
        record = .constant(nil)
        onAway = nil
    }

    public var body: some View {
        if let server {
            // A link can replace one page by another at the same place. The model belongs to its first page.
            SjelWebSlot(server: server, start: start, record: record, onAway: onAway).id(start)
        } else {
            ContentUnavailableView("No Web Address", systemImage: "globe", description: Text("This device has no address of the web app."))
        }
    }
}

/// Takes the page when the view appears and gives it back when the view goes.
private struct SjelWebSlot: View {
    let server: URL
    let start: SjelWebModel.Start
    let record: Binding<String?>
    let onAway: (() -> Void)?
    @State private var model: SjelWebModel?
    /// Whether the page filled the screen when its tab went. A bar that comes back in between leaves its room at the top of the page.
    @State private var filled = false

    var body: some View {
        ZStack {
            Color.clear
            if let model { SjelWebPage(model: model, record: record, onAway: onAway) }
        }
        #if os(iOS)
        .toolbarVisibility(model?.fillsScreen ?? filled ? .hidden : .automatic, for: .navigationBar)
        #endif
        .onAppear {
            if let model { model.isOpen = true } else { model = SjelWebPages.shared.open(server: server, start: start) }
        }
        .onDisappear {
            // A tab keeps its state. Without this, two views could hold one page.
            guard let model else { return }
            filled = model.fillsScreen
            if SjelWebPages.shared.close(model) { self.model = nil }
        }
    }
}

private struct SjelWebPage: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(\.sjelPageZoom) private var zoom
    #endif
    let model: SjelWebModel
    @Binding var record: String?
    let onAway: (() -> Void)?
    @State private var attempt = 0

    var body: some View {
        WebView(model.page)
            .webViewContentBackground(.hidden)
            #if os(macOS)
            .webZoom(zoom)
            #endif
            .opacity(model.isVisible ? 1 : 0)
            .overlay {
                switch model.state {
                case .loading where !model.isVisible: ProgressView()
                case .loading, .shown: EmptyView()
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
                takeRecord()
                await model.run()
            }
            .onChange(of: record) { takeRecord() }
            .onChange(of: model.state) { _, state in
                if state == .problem(.away) { onAway?() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, case .problem = model.state { attempt += 1 }
                // The iPhone share extension saves in another process.
                if phase == .active, model.state == .shown { Task { await model.notifyReading() } }
            }
            .onReceive(NotificationCenter.default.publisher(for: SharedItemQueue.readingSaved)) { _ in
                Task { await model.notifyReading() }
            }
            .toolbar {
                #if os(macOS)
                ToolbarItemGroup(placement: .navigation) {
                    back.disabled(!model.canGoBack)
                }
                #else
                // The page has its own large title. The one of the app stays for VoiceOver and the Back menu.
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                if model.canGoBack {
                    ToolbarItem(placement: .topBarTrailing) { back }
                }
                #endif
            }
            #if os(iOS)
            // The page has no sky of its own here, so the background of the app shows behind it and behind the bars.
            // On macOS, GlassWindow already draws the window backdrop.
            .sjelBackdrop(hour: Calendar.current.component(.hour, from: .now))
            #endif
            .accessibilityIdentifier("sjel.web")
    }

    private func takeRecord() {
        guard let named = record else { return }
        record = nil
        model.choose(named)
    }

    /// Back inside the web app. The chevrons beside it belong to the app itself.
    private var back: some View {
        Button("Previous Page", systemImage: "arrow.uturn.backward") { model.goBack() }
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
    /// True once the response commits so content draws before every subresource finishes.
    private(set) var isVisible = false
    @ObservationIgnored let page: WebPage
    @ObservationIgnored var openOutside: (URL) -> Void = { _ in }
    @ObservationIgnored let server: URL
    @ObservationIgnored let start: Start
    /// A view shows the page now.
    @ObservationIgnored var isOpen = false
    /// The page to load again after a problem.
    @ObservationIgnored private(set) var wanted: URL
    /// The answer that stopped the last load.
    @ObservationIgnored private var stopped: Problem?

    enum Start: Hashable { case area(SjelWebArea), record([String]) }

    /// The web app leaves out its menu for this name in the user agent: `isScreen` in `web/src/lib/screens/embedded.ts`.
    static let agent = "SjelScreen/1"

    /// The page of each area that was open last, until the app quits. The view goes when the owner opens another part of the app.
    private static var last: [URL: URL] = [:]

    /// Nil for a record, which is not remembered.
    @ObservationIgnored private let area: SjelWebArea?
    /// The first page of the area.
    @ObservationIgnored private let areaStart: URL?
    /// The path that draws to every edge. A page that a link opens from there gets the bar of the app with its way back.
    @ObservationIgnored private let fillingPath: String?

    init(server: URL, start: Start) {
        self.server = server
        self.start = start
        func address(_ path: [String]) -> URL { path.reduce(server) { $0.appending(component: $1) } }
        switch start {
        case .area(let area):
            let first = address(area.path)
            self.area = area
            areaStart = first
            fillingPath = area.fillsScreen ? first.path() : nil
            wanted = Self.last[first] ?? first
        case .record(let path):
            area = nil
            areaStart = nil
            fillingPath = nil
            wanted = address(path)
        }
        let links = Links()
        var configuration = WebPage.Configuration()
        configuration.applicationNameForUserAgent = Self.agent
        #if os(iOS)
        // Only then does iOS run the service worker, which keeps the pages for a time without a connection.
        configuration.limitsNavigationsToAppBoundDomains = Self.isAppBound(server, domains: Bundle.main.object(forInfoDictionaryKey: "WKAppBoundDomains"))
        #endif
        page = WebPage(configuration: configuration, navigationDecider: links, dialogPresenter: FileDialogs())
        links.model = self
        #if DEBUG
        page.isInspectable = true
        #endif
    }

    /// A page on another domain would not load with the limit. A build without the address has an empty entry.
    static func isAppBound(_ server: URL, domains: Any?) -> Bool {
        guard let host = server.host(), let domains = domains as? [String] else { return false }
        return domains.contains(host)
    }

    /// Runs until the view goes, or until a problem that the owner has to see.
    func run() async {
        while !Task.isCancelled {
            do {
                if await !isHere() {
                    state = .loading
                    isVisible = false
                    stopped = nil
                    for try await event in page.load(URLRequest(url: wanted, timeoutInterval: 15)) {
                        if event == .committed { isVisible = true }
                        if event == .finished { break }
                    }
                    guard !Task.isCancelled else { return }
                    isVisible = true
                    state = .shown
                }
                try await follow()
            } catch WebPage.NavigationError.webContentProcessTerminated {
                // iOS ends the process of a page in the background to free memory. Load it again.
                wanted = shownPage ?? wanted
                isVisible = false
                state = .loading
                continue
            } catch {
                if !Task.isCancelled {
                    isVisible = false
                    state = .problem(stopped ?? .away)
                }
                return
            }
        }
    }

    /// Whether the page is still open from the last time. The system can end its process while another screen shows.
    private func isHere() async -> Bool {
        guard state == .shown else { return false }
        let address = try? await page.callJavaScript("return location.origin + location.pathname") as? String
        if address.flatMap(URL.init(string:)).map({ Self.way(to: $0, from: server, tapped: false) == .page }) == true { return true }
        if !Task.isCancelled { wanted = shownPage ?? wanted }
        return false
    }

    /// Chooses a record on the page of this area. The open map answers the event when it knows the record. Otherwise the page loads with it.
    func choose(_ record: String) {
        // A person never stands in an address.
        guard let areaStart, !["person", "circle"].contains(record.prefix { $0 != ":" }) else { return }
        let address = areaStart.appending(queryItems: [URLQueryItem(name: "at", value: record)])
        guard state == .shown, shownPage?.path() == areaStart.path() else { return load(address) }
        Task {
            let js = "return document.dispatchEvent(new CustomEvent('sjel-map-record', { detail: record, cancelable: true }))"
            let isIgnored = try? await page.callJavaScript(js, arguments: ["record": record]) as? Bool
            if isIgnored != false { load(address) }
        }
    }

    /// Before the first load, `run` takes the address.
    private func load(_ address: URL) {
        wanted = address
        if state == .shown { page.load(URLRequest(url: address, timeoutInterval: 15)) }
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

    /// The menu of the web app changes the address without a load, so no navigation decision reports it.
    private var shownPage: URL? {
        page.url.flatMap { Self.way(to: $0, from: server, tapped: false) == .page ? $0 : nil }
    }

    /// Ask Reading for fresh records without reloading the page and losing a draft.
    func notifyReading() async {
        guard let shownPage, SjelWebArea.of(shownPage.pathComponents.filter { $0 != "/" }) == .reading else { return }
        _ = try? await page.callJavaScript("document.dispatchEvent(new Event('sjel-reading-saved'))")
    }

    /// A link can lead to another area. Its page belongs to that one, so this area keeps the page that it had.
    func remember() {
        let page = shownPage ?? wanted
        guard let areaStart, SjelWebArea.of(page.pathComponents.filter { $0 != "/" }) == area else { return }
        Self.last[areaStart] = page
    }

    /// The list of WebKit reports no change when the page changes its address by itself. The address does.
    var canGoBack: Bool {
        page.url != nil && !page.backForwardList.backList.isEmpty
    }

    var fillsScreen: Bool { state == .shown && fillingPath != nil && page.url?.path() == fillingPath }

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

/// `WebPage` answers a file field with nothing until the app shows a picker.
private struct FileDialogs: WebPage.DialogPresenting {
    func handleFileInputPrompt(parameters: WKOpenPanelParameters, initiatedBy frame: WebPage.FrameInfo) async -> WebPage.FileInputPromptResult {
        #if os(macOS)
        let panel = NSOpenPanel()
        (panel.allowsMultipleSelection, panel.canChooseDirectories) = (parameters.allowsMultipleSelection, parameters.allowsDirectories)
        let answer = if let window = NSApp.keyWindow { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        return answer == .OK ? .selected(panel.urls) : .cancel
        #else
        let files = await PhotoChooser().choose(several: parameters.allowsMultipleSelection)
        return files.isEmpty ? .cancel : .selected(files)
        #endif
    }
}

#if os(iOS)
/// The photo picker of the system. The pages of the web app ask only for pictures and videos.
@MainActor private final class PhotoChooser: NSObject, PHPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
    private var closed: CheckedContinuation<Void, Never>?
    private var chosen: [NSItemProvider] = []
    /// The page reads the copies after the picker closed, so they stay until the next choice.
    private static let folder = URL.temporaryDirectory.appending(path: "Chosen photos")

    func choose(several: Bool) async -> [URL] {
        let scene = UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        guard var top = scene?.keyWindow?.rootViewController else { return [] }
        while let next = top.presentedViewController { top = next }
        var settings = PHPickerConfiguration()
        settings.selectionLimit = several ? 20 : 1
        settings.filter = .any(of: [.images, .videos])
        let picker = PHPickerViewController(configuration: settings)
        picker.delegate = self
        picker.presentationController?.delegate = self
        await withCheckedContinuation { closed = $0; top.present(picker, animated: true) }
        try? FileManager.default.removeItem(at: Self.folder)
        var files: [URL] = []
        for one in chosen { if let file = await Self.copy(one) { files.append(file) } }
        return files
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        chosen = results.map(\.itemProvider)
        finish()
    }
    /// Swiped away.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish() }
    private func finish() {
        closed?.resume()
        closed = nil
    }

    private static func copy(_ photo: NSItemProvider) async -> URL? {
        guard let type = [UTType.image, .movie].first(where: { photo.hasItemConformingToTypeIdentifier($0.identifier) }) else { return nil }
        let target = folder.appending(path: UUID().uuidString)
        return await withCheckedContinuation { done in
            // The file goes when this closure ends.
            _ = photo.loadFileRepresentation(forTypeIdentifier: type.identifier) { file, _ in
                guard let file else { return done.resume(returning: nil) }
                let kept = target.appending(path: file.lastPathComponent)
                do {
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: file, to: kept)
                    done.resume(returning: kept)
                } catch { done.resume(returning: nil) }
            }
        }
    }
}
#endif
