import Foundation
import Testing
@testable import SjelKit

/// The real page of the web app in a real web view, with the invented map.
@MainActor struct HomelabMapScreenTests {
    private static let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../web/src/lib/screens/map.html").standardized

    @Test func drawsTheMapAndLeadsBackToTheApp() async throws {
        let screen = try HomelabMapScreen.read(Data(contentsOf: Self.file), askedAt: .now)
        let map = try HomelabMap.read(SampleHomelabServer.map(), askedAt: .now)
        var opened: [String] = []
        let page = HomelabMapWebView.page { opened.append($0) }
        #expect(await HomelabMapWebView.start(page, screen: screen, map: map, chosen: "technology:Svelte"))
        #expect(try await page.callJavaScript("return document.querySelector('#about h1').textContent") as? String == "Svelte")
        _ = try await page.callJavaScript("[...document.querySelectorAll('#about button')].find((b) => b.textContent === 'Open the details').click()")
        for _ in 0..<50 where opened.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(opened == ["technology:Svelte"])
        // A refresh keeps the choice.
        #expect(try await HomelabMapWebView.show(map, at: nil, in: page) == map.nodes.count)
        #expect(try await page.callJavaScript("return document.querySelector('#about h1').textContent") as? String == "Svelte")
    }

    @Test func refusesAnotherPage() {
        #expect(throws: HomelabFailure.unreachable) { try HomelabMapScreen.read(Data("<p>Sign in</p>".utf8), askedAt: nil) }
        #expect(throws: HomelabFailure.unsupported) { try HomelabMapScreen.read(Data(#"<meta name="sjel-screen" content="2">"#.utf8), askedAt: nil) }
    }
}
