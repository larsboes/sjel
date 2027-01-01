import Foundation

/// The pages of the web app that stay open after their view went, so that they show again at once.
/// A page is the largest thing in the memory of the app, so only a few stay, and none when the system needs the memory.
@MainActor final class SjelWebPages {
    static let shared = SjelWebPages()

    #if os(macOS)
    static let most = 3
    #else
    static let most = 2
    #endif

    /// The one that was open last is at the end.
    private(set) var kept: [SjelWebModel] = []
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    init() {
        pressure.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.freeMemory() } }
        pressure.activate()
    }

    /// The page for a view that appears. A page belongs to one view at a time, and WebKit stops the app when two show it.
    func open(server: URL, start: SjelWebModel.Start) -> SjelWebModel {
        let model = kept.first { !$0.isOpen && $0.server == server && $0.start == start } ?? SjelWebModel(server: server, start: start)
        model.isOpen = true
        return model
    }

    /// The view went. True when the page stays here.
    func close(_ model: SjelWebModel) -> Bool {
        model.isOpen = false
        model.remember()
        kept.removeAll { $0 === model }
        // A record opens on its own path each time, and a page with a problem has to load again.
        guard case .area = model.start, model.state == .shown else { return false }
        kept.removeAll { !$0.isOpen && $0.start == model.start }
        kept.append(model)
        // The map takes longest to draw and has its own tab, so another page goes first.
        while kept.count > Self.most { kept.remove(at: kept.firstIndex { $0.start != .area(.world) } ?? 0) }
        return true
    }

    func freeMemory() { kept.removeAll { !$0.isOpen } }
}
