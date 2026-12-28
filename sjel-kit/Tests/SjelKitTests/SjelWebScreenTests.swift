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

    /// The page must know that it is in the app before its own first script runs.
    @Test func marksThePageBeforeItDraws() async throws {
        let model = SjelWebModel(server: Self.server, path: "rooms")
        let html = "<!doctype html><html><head><script>window.first = 'app' in document.documentElement.dataset</script></head><body></body></html>"
        for try await event in model.page.load(simulatedRequest: URLRequest(url: Self.server.appending(path: "rooms")), responseHTML: html) where event == .finished { break }
        #expect(try await model.page.callJavaScript("return window.first") as? Bool == true)
    }

    @Test func showsThatTheHomelabIsAway() async throws {
        // Nothing listens on port 9.
        let model = SjelWebModel(server: try #require(URL(string: "http://127.0.0.1:9")), path: "rooms")
        await model.run()
        #expect(model.state == .problem(.away))
    }
}
