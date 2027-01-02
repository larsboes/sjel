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

    @Test func aNewShareNotifiesOnlyAnOpenReadingPage() async throws {
        for area in [SjelWebArea.reading, .projects] {
            let model = SjelWebModel(server: Self.server, start: .area(area))
            let html = "<!doctype html><script>document.addEventListener('sjel-reading-saved', () => document.title = 'saved')</script>"
            for try await event in model.page.load(simulatedRequest: URLRequest(url: model.wanted), responseHTML: html) where event == .finished { break }
            await model.notifyReading()
            let title = try await model.page.callJavaScript("return document.title") as? String
            #expect(title == (area == .reading ? "saved" : ""))
        }
    }

    /// The view goes when the owner opens another part of the app. The next one starts where it was.
    @Test func opensThePageThatWasOpenLast() async throws {
        let server = try #require(URL(string: "https://last.example"))
        let first = SjelWebModel(server: server, start: .area(.rooms))
        #expect(first.wanted.absoluteString == "https://last.example/rooms")
        let html = "<!doctype html><script>history.pushState({}, '', '/rooms/north/2')</script>"
        for try await event in first.page.load(simulatedRequest: URLRequest(url: first.wanted), responseHTML: html) where event == .finished { break }
        _ = try await first.page.callJavaScript("return location.pathname")
        first.remember()
        let trip = SjelWebModel(server: server, start: .record(["trips", "north/east"]))
        #expect(trip.wanted.absoluteString == "https://last.example/trips/north%2Feast")
        trip.remember()
        #expect(SjelWebModel(server: server, start: .area(.rooms)).wanted.path() == "/rooms/north/2")
        #expect(SjelWebModel(server: server, start: .area(.wishlist)).wanted.path() == "/gear/wishlist", "each area remembers only its own page")
    }

    /// A link can lead out of the area. Finance must not open on a goal the next time.
    @Test func remembersNoPageOfAnotherArea() async throws {
        let server = try #require(URL(string: "https://away.example"))
        let finance = SjelWebModel(server: server, start: .area(.finance))
        let html = "<!doctype html><script>history.pushState({}, '', '/life/goals/1')</script>"
        for try await event in finance.page.load(simulatedRequest: URLRequest(url: finance.wanted), responseHTML: html) where event == .finished { break }
        let shown = try await finance.page.callJavaScript("return location.pathname") as? String
        #expect(shown == "/life/goals/1")
        finance.remember()
        #expect(SjelWebModel(server: server, start: .area(.finance)).wanted.path() == "/finance")
    }

    @Test(arguments: [
        ("finance", .finance), ("finance/taxes", .finance), ("finance/investments", .investments), ("gear/wishlist/decide", .wishlist), ("gear/a", nil),
        ("calendar", .calendar), ("calendar/timeline", .timeline), ("calendar/hours", .hours), ("explore", .explore), ("explore/map", .world), ("life/goals/a", .life), ("life/board", .board), ("tools/packages/npm/a", .packages), ("mapper", nil), ("", nil)
    ] as [(String, SjelWebArea?)])
    func aPageBelongsToItsClosestArea(path: String, area: SjelWebArea?) {
        #expect(SjelWebArea.of(path.split(separator: "/").map(String.init)) == area)
    }

    /// The web app looks for this name to leave out its menu.
    @Test func saysThatItIsAScreen() async throws {
        let model = SjelWebModel(server: Self.server, start: .area(.life))
        for try await event in model.page.load(simulatedRequest: URLRequest(url: Self.server), responseHTML: "<!doctype html>") where event == .finished { break }
        let agent = try await model.page.callJavaScript("return navigator.userAgent") as? String
        #expect(agent?.contains(SjelWebModel.agent) == true)
    }

    @Test func everyAreaHasItsOwnPage() {
        #expect(Set(SjelWebArea.allCases.map(\.path)).count == SjelWebArea.allCases.count)
        #expect(SjelRoute(url: URL(string: "sjel://web")!) == nil, "the whole web app is no screen any more")
    }

    @Test func theMapOpensWithARecordAndNeverWithAPersonInItsAddress() {
        func address(_ record: String) -> String {
            let model = SjelWebModel(server: Self.server, start: .area(.world))
            model.choose(record)
            return model.wanted.absoluteString
        }
        #expect(address("event:42").hasSuffix("/explore/map?at=event:42"))
        for hidden in ["person:7", "circle:7"] { #expect(address(hidden).hasSuffix("/explore/map")) }
    }

    @Test func keepsCopiesOnlyForTheDomainOfTheBuild() throws {
        let server = try #require(URL(string: "https://sjel.example:8443"))
        #expect(SjelWebModel.isAppBound(server, domains: ["sjel.example"]))
        for other in [nil, [""], ["example"]] as [[String]?] { #expect(!SjelWebModel.isAppBound(server, domains: other)) }
    }

    @Test func showsThatTheHomelabIsAway() async throws {
        // Nothing listens on port 9.
        let model = SjelWebModel(server: try #require(URL(string: "http://127.0.0.1:9")), start: .area(.life))
        await model.run()
        #expect(model.state == .problem(.away))
    }
}
