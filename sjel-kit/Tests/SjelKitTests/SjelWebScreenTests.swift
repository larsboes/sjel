import Foundation
import Testing
import WebKit
@testable import SjelKit

@MainActor struct SjelWebScreenTests {
    private static let server = URL(string: "https://sjel.example")!

    @Test(arguments: [
        ("https://sjel.example/rooms/a/b?layout=1", true, SjelWebModel.Way.page), ("https://sjel.example/rooms", false, .page),
        ("https://sjel.example:8443/", true, .outside), ("https://shop.example/desk", true, .outside), ("sjel://rooms", true, .outside),
        ("https://shop.example/desk", false, .nowhere), ("javascript:alert(1)", true, .nowhere), ("file:///etc/hosts", true, .nowhere)
    ])
    func keepsOnlyTheWebAppInside(link: String, tapped: Bool, way: SjelWebModel.Way) throws {
        #expect(SjelWebModel.way(to: try #require(URL(string: link)), from: Self.server, tapped: tapped) == way)
    }

    @Test func saysWhatIsWrong() {
        #expect(SjelWebModel.Problem(status: 200) == nil)
        #expect(SjelWebModel.Problem(status: 403) == .refused)
        #expect(SjelWebModel.Problem(status: 502) == .away)
        #expect(SjelWebModel.Problem(status: 404) == .status(404))
    }

    /// The view goes when the owner opens another part of the app. The next one starts where it was.
    @Test func opensThePageThatWasOpenLast() async throws {
        let server = try #require(URL(string: "https://last.example"))
        let first = SjelWebModel(server: server)
        #expect(first.wanted == server)
        let html = "<!doctype html><script>history.pushState({}, '', '/rooms')</script>"
        for try await event in first.page.load(simulatedRequest: URLRequest(url: server), responseHTML: html) where event == .finished { break }
        _ = try await first.page.callJavaScript("return location.pathname")
        first.remember()
        let trip = SjelWebModel(server: server, startAt: ["trips", "north/east"])
        #expect(trip.wanted.absoluteString == "https://last.example/trips/north%2Feast")
        trip.remember()
        #expect(SjelWebModel(server: server).wanted.path() == "/rooms")
    }

    @Test func showsThatTheHomelabIsAway() async throws {
        // Nothing listens on port 9.
        let model = SjelWebModel(server: try #require(URL(string: "http://127.0.0.1:9")))
        await model.run()
        #expect(model.state == .problem(.away))
    }
}
