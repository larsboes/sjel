import Foundation
import Testing
@testable import SjelKit

@Suite struct EventPageReaderTests {
    private let url = URL(string: "https://events.example/tide")!
    private func page(_ json: String) -> String { "<html><head><title>Shop</title><script type=\"application/ld+json\">\(json)</script></head></html>" }

    @Test func theDataForSearchEnginesFillsTheEvent() {
        let found = EventPageReader.parse(page("""
        {"@graph":[{"@type":"WebPage"},{"@type":["MusicEvent"],"name":"Tide &amp; Salt","startDate":"2027-05-08T20:00:00+09:00","endDate":"2027-05-09T01:00:00+09:00",
        "location":{"@type":"Place","name":"Pier Hall","address":{"addressLocality":"Lumen Bay","addressCountry":"JP"},"geo":{"latitude":"35.5","longitude":139.25}},
        "offers":[{"price":"24.50","priceCurrency":"EUR"}],"description":"<p>One   night</p>"}]}
        """), url: url)
        #expect(found.name == "Tide & Salt" && !found.isGuess)
        #expect(found.values == ["url": "https://events.example/tide", "kind": "music", "day": "2027-05-08", "time": "20:00", "end_time": "01:00", "venue": "Pier Hall", "city": "Lumen Bay",
                                 "country": "Japan", "coordinates": .words(["35.5", "139.25"]), "price": "€24.50", "summary": "One night"])
    }

    @Test func aFestivalOfSeveralDaysHasItsLastDay() {
        let found = EventPageReader.parse(page(#"[{"@type":"Festival","name":"Lantern week","startDate":"2027-06-01","endDate":"2027-06-04T00:00"}]"#), url: url)
        #expect(found.values["end_day"] == "2027-06-04" && found.values["kind"] == "festival")
        #expect(found.values["time"] == nil && found.values["end_time"] == nil)
    }

    @Test(arguments: [(#""Event""#, nil), (#""https://schema.org/VisualArtsEvent""#, "visual arts"), (#"["Event","ComedyEvent"]"#, "comedy")])
    func theTypeOfTheEventIsItsKind(_ type: String, _ kind: String?) {
        #expect(EventPageReader.parse(page(#"{"@type":\#(type),"name":"Tide","startDate":"2027-06-01"}"#), url: url).values["kind"]?.text == kind)
    }

    @Test(arguments: [
        ("<title>Night &#8211; Shop</title>", "Night – Shop"), ("<title>x</title><meta property=\"og:title\" content=\"Harbour day\">", "Harbour day"),
        ("<script type=\"application/ld+json\">{broken</script><title>Kept</title>", "Kept"), ("", "")
    ])
    func withoutDataOnlyTheTitleIsKnown(_ html: String, _ name: String) {
        let found = EventPageReader.parse(html, url: url)
        #expect(found.name == name && found.isGuess && found.values == ["url": "https://events.example/tide"])
    }

    @Test func aBadAnswerSaysSo() async {
        let reader = EventPageReader { request in (Data(), HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!) }
        await #expect(throws: EventPageReader.Failure.unreachable) { try await reader.read(url) }
        await #expect(throws: EventPageReader.Failure.noLink) { try await reader.read(URL(string: "file:///etc/hosts")!) }
    }
}
