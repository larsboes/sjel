#if os(macOS)
import AppKit
import Network
import SwiftUI
import Testing
@testable import SjelKit

/// Answers each request with one small page and counts what was asked.
private actor PageServer {
    private static let page = """
    <!doctype html><title>new</title><script>
    document.addEventListener('sjel-map-record', (e) => { if (e.detail === 'place:1') { e.preventDefault(); document.title = e.detail } })
    </script>
    """
    private var listener: NWListener?
    private(set) var asked: [String] = []

    func start() async throws -> URL {
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
                Task { await self.note(path) }
                let body = Self.page
                let answer = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .global())
        while listener.port == nil || listener.port == 0 { try await Task.sleep(for: .milliseconds(5)) }
        return URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")!
    }
    private func note(_ path: String) { if !path.hasPrefix("/favicon") { asked.append(path) } }
    func stop() { listener?.cancel() }
}

@MainActor @Observable private final class Shown {
    var area: SjelWebArea? = .world
    var record: String?
}
private struct Switcher: View {
    @Bindable var shown: Shown
    let server: URL
    var body: some View {
        if let area = shown.area { SjelWebScreen(server: server, area: area, record: $shown.record).id(area) } else { Text("Native") }
    }
}

@MainActor @Suite(.serialized) struct SjelWebPagesTests {
    private func wait(_ what: Comment, _ isTrue: () async -> Bool) async throws {
        for _ in 0..<1000 { if await isTrue() { return }; try await Task.sleep(for: .milliseconds(10)) }
        Issue.record(what)
    }

    @Test func aPageThatWasOpenShowsAgainWithoutALoad() async throws {
        let web = PageServer()
        let server = try await web.start()
        let shown = Shown()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.contentView = NSHostingView(rootView: Switcher(shown: shown, server: server))
        window.orderFrontRegardless()
        defer { window.close() }
        let pages = SjelWebPages.shared
        func kept(_ area: SjelWebArea) -> SjelWebModel? { pages.kept.first { $0.server == server && $0.start == .area(area) } }
        func loads(_ path: String) async -> Int { await web.asked.count { $0 == path } }

        try await wait("the map loads") { await loads("/explore/map") == 1 }
        // The first visit has to end before the page can stay.
        try await Task.sleep(for: .milliseconds(500))
        shown.area = .rooms
        try await wait("the map stays") { kept(.world) != nil }
        let map = try #require(kept(.world))
        try await wait("Rooms loads") { await loads("/rooms") == 1 }
        for next in [SjelWebArea.world, nil, .world, .rooms, .world] {
            shown.area = next
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(map.isOpen && map.state == .shown && kept(.world) === map)
        #expect(await loads("/explore/map") == 1, "the map that was open shows again")

        // The open map chooses a record by itself. One that it does not know comes with a load.
        shown.record = "place:1"
        try await wait("the map chooses") { map.page.title == "place:1" }
        #expect(shown.record == nil)
        #expect(await web.asked.allSatisfy { !$0.contains("at=") })
        shown.record = "place:2"
        try await wait("the map loads with the record") { await loads("/explore/map?at=place:2") == 1 }

        // Another screen can name a record while the map is closed.
        shown.area = nil
        try await wait("the map closes") { !map.isOpen }
        shown.record = "place:1"
        shown.area = .world
        try await wait("the map chooses when it opens") { map.page.title == "place:1" }

        shown.area = nil
        try await wait("the map closes again") { !map.isOpen }
        pages.freeMemory()
        #expect(kept(.world) == nil)
        shown.area = .world
        try await wait("without the kept page it loads again") { await web.asked.count { $0.hasPrefix("/explore/map") } == 3 }
        await web.stop()
    }

    @Test func onlyAFewPagesStayAndTheMapGoesLast() async throws {
        let web = PageServer()
        let server = try await web.start()
        let pages = SjelWebPages()
        func visit(_ start: SjelWebModel.Start) async throws -> Bool {
            let model = pages.open(server: server, start: start)
            let run = Task { await model.run() }
            try await wait("the page shows") { model.state == .shown }
            run.cancel()
            return pages.close(model)
        }
        for area in [SjelWebArea.world, .rooms, .explore, .board] { #expect(try await visit(.area(area))) }
        #expect(pages.kept.map(\.start) == [.area(.world), .area(.explore), .area(.board)])
        #expect(try await visit(.record(["trips", "a"])) == false, "a record opens on its own path each time")

        // Two views never hold one page.
        let first = pages.open(server: server, start: .area(.world)), second = pages.open(server: server, start: .area(.world))
        #expect(first !== second)
        pages.freeMemory()
        #expect(pages.kept.map(\.start) == [.area(.world)], "an open page stays")
        await web.stop()
    }

    @Test func aPageWithAProblemLoadsAgain() async throws {
        let pages = SjelWebPages()
        let model = pages.open(server: try #require(URL(string: "http://127.0.0.1:9")), start: .area(.life))
        await model.run()
        #expect(!pages.close(model) && pages.kept.isEmpty)
    }
}
#endif
