import CoreGraphics
import Foundation
import ImageIO
import Testing
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
@testable import SjelKit

@Suite struct SharedItemTests {
    private let link = URL(string: "https://example.com/tide")!
    private func queue() -> SharedItemQueue { SharedItemQueue(folder: .temporaryDirectory.appending(path: "shared-\(UUID().uuidString)")) }

    @Test func aReadingLinkNeedsNoTitleAndRetriesTheOriginalCapture() async throws {
        let queue = queue(), link = URL(string: "https://example.com/paper#results")!
        defer { try? FileManager.default.removeItem(at: queue.folder) }
        let item = SharedItem(kind: .reading, text: "", link: link, values: ["venue": "Pier"], reason: "  Compare two tools.  ")
        #expect(item.name == link.absoluteString)
        #expect(SharedItem(kind: .reading, text: "C# | Tools\n today", link: link).name == "C# | Tools today")
        #if os(macOS)
        let source: RecordValue = "Mac"
        #else
        let source: RecordValue = "iPhone"
        #endif
        #expect(item.values == ["url": .text(link.absoluteString), "reason": "Compare two tools.", "source": source])
        try queue.keep(item)
        let store = RecordStore(server: URL(string: "https://sjel.example")!, folder: queue.folder) { _ in throw URLError(.notConnectedToInternet) }
        #expect(try await queue.send(item, to: store, keepsOutbox: true) == .waiting)
        let retry = try #require(queue.items().first)
        #expect(retry == item)
        let online = RecordStore(server: URL(string: "https://sjel.example")!, folder: queue.folder) { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/api/records/reading")
            #expect(request.value(forHTTPHeaderField: "X-Sjel") == "1")
            let body = try JSONDecoder().decode([String: RecordValue].self, from: try #require(request.httpBody))
            #expect(body["id"]?.text == item.id.uuidString.lowercased())
            #expect(body["values"] == .group(item.values))
            return (Data(#"{"known":true,"name":"First title"}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(try await queue.send(retry, to: online, keepsOutbox: true) == .known("First title"))
        #expect(queue.items().isEmpty)
    }

    @Test func aLinkInTextTakesPrecedenceOverItsPreview() {
        let title = NSAttributedString(string: "Tides")
        let shared = SharedItem.sharedText([title, NSAttributedString(string: link.absoluteString)], link: nil)
        #expect(shared.link == link && shared.text == "Tides")
        let words = NSAttributedString(string: "Tides \(link.absoluteString)")
        #expect(SharedItem.sharedText([words], link: nil).text == "Tides")
        let target = URL(string: "https://example.com/other")!
        #expect(SharedItem.sharedText([words], link: target).link == target)
        #expect(SharedItem.sharedText([title], link: nil).link == nil)
        #if os(macOS) || os(iOS)
        let rich = NSAttributedString(string: "Tides", attributes: [.link: link])
        #expect(SharedItem.sharedText([rich], link: nil).link == link)
        #endif
    }

    @Test func firstSaveKeepsItsPlaceAndARefusalDoesNotBlockOtherLinks() async throws {
        let queue = queue()
        defer { try? FileManager.default.removeItem(at: queue.folder) }
        let first = SharedItem(id: UUID(uuidString: "ffffff00-0000-4000-8000-000000000001")!, kind: .reading, text: "First", link: link)
        let second = SharedItem(id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!, kind: .reading, text: "Second", link: link)
        let store = RecordStore(server: URL(string: "https://sjel.example")!, folder: queue.folder) { request in
            let body = try JSONDecoder().decode([String: RecordValue].self, from: try #require(request.httpBody))
            let reject = body["name"] == "First"
            let answer = reject ? #"{"error":"Choose a different title."}"# : #"{"known":false,"name":"Second"}"#
            return (Data(answer.utf8), HTTPURLResponse(url: request.url!, statusCode: reject ? 422 : 200, httpVersion: nil, headerFields: nil)!)
        }
        try queue.keep(first)
        await #expect(throws: RecordStore.Failure.refused("Choose a different title.")) {
            try await queue.send(first, to: store, keepsOutbox: false)
        }
        #expect(queue.items().isEmpty && queue.refusals().isEmpty)

        try queue.keep(first)
        try queue.keep(second)
        let file = queue.folder.appending(path: first.id.uuidString + ".json")
        let other = queue.folder.appending(path: second.id.uuidString + ".json")
        let sameTime = Date(timeIntervalSince1970: 1_700_000_000)
        for path in [file, other] { try FileManager.default.setAttributes([.creationDate: sameTime], ofItemAtPath: path.path) }
        #expect(queue.items() == [second, first])
        try FileManager.default.setAttributes([.creationDate: sameTime.addingTimeInterval(-3600)], ofItemAtPath: file.path)
        #expect(queue.items() == [first, second])
        #expect(await queue.sendAll(to: store).isEmpty)
        #expect(queue.items().isEmpty)
        let refused = try #require(queue.refusals().first)
        #expect(refused.item == first && refused.message == "Choose a different title.")
        try queue.discard(refused)
        #expect(queue.refusals().isEmpty)
    }

    @Test func privateLinksStayOutOfTheReadingQueue() {
        let queue = queue()
        for raw in ["file:///tmp/test", "http://127.0.0.1", "https://host.local/a", "https://private.ts.net/a",
                    "https://user@example.com", "https://example.com/a?access_token=sample", "https://example.com/a#sig=demo"] {
            let item = SharedItem(kind: .reading, text: "Article", link: URL(string: raw))
            #expect(throws: RecordStore.Failure.self) { try queue.keep(item) }
        }
        #expect(queue.items().isEmpty)
    }

    @Test func theWordsOfATaskHaveADayButTheNameOfAnEventStays() {
        let task = SharedItem(kind: .task, text: "Buy the ticket tomorrow 9:00", link: link, values: ["venue": "Pier Hall"], now: PlanCaptureTests.now, calendar: PlanCaptureTests.calendar)
        #expect(task.name == "Buy the ticket")
        #expect(task.values["remind_at"] != nil && task.values["url"]?.text == link.absoluteString)
        #expect(task.values["venue"] == nil)
        let event = SharedItem(kind: .event, text: "Tide tomorrow", link: link, values: ["venue": "Pier Hall"], verdict: .maybe)
        #expect(event.name == "Tide tomorrow")
        #expect(event.values == ["venue": "Pier Hall", "verdict": "maybe", "url": .text(link.absoluteString)])
        let page = SharedItem(kind: .idea, text: "Five ideas for tomorrow", isTyped: false, link: link)
        #expect(page.name == "Five ideas for tomorrow" && page.values["due"] == nil)
        #expect(SharedItem(kind: .idea, text: "A shelf", link: URL(string: "file:///etc/hosts")).values == ["status": "idea"])
    }

    @Test func anItemStaysOnTheDeviceUntilItsRecordIsSafe() async throws {
        let server = SampleRecordServer(), queue = queue(), item = SharedItem(kind: .event, text: "Tide", link: link)
        try queue.keep(item)
        server.set { $0.line = .down }
        #expect(try await queue.send(item, to: server.store(), keepsOutbox: false) == .waiting)
        #expect(queue.items() == [item])

        // The answer of the web app is lost, so the share sheet cannot know that the record arrived.
        server.set { $0.line = .losesAnswers }
        #expect(try await queue.send(item, to: server.store(), keepsOutbox: false) == .waiting)
        #expect(queue.items() == [item])
        server.set { $0.line = .up }
        #expect(await queue.sendAll(to: server.store()).isEmpty)
        #expect(queue.items().isEmpty)
        #expect(server.state.withLock { $0.records.map(\.name) } == ["Tide"])
    }

    @Test func theSameLinkCountsOnceAndARefusedItemStays() async throws {
        let server = SampleRecordServer(SharedRecord(id: "1", name: "Tide & Salt", revision: "1", fields: ["url": .text(link.absoluteString)])), queue = queue()
        let again = SharedItem(kind: .event, text: "Tide", link: link, verdict: .go), other = SharedItem(kind: .task, text: "Water", link: nil)
        try queue.keep(again)
        #expect(try await queue.send(again, to: server.store(), keepsOutbox: false) == .known("Tide & Salt"))
        #expect(server.record("1")?.fields["verdict"] == "go")
        #expect(queue.items().isEmpty)
        try queue.keep(other)
        server.set { $0.editable = false }
        #expect(await queue.sendAll(to: server.store()).count == 1)
        #expect(queue.items() == [other])
    }

    @Test func aPictureGoesToTheBoardOnceAndWaitsWithoutAConnection() async throws {
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        try Self.photo(width: 2400, height: 1200).write(to: file)
        let picture = try #require(SharedPicture(file)), server = SampleRecordServer(), queue = queue()
        #expect(picture.ratio == 0.5)
        #expect(Self.size(picture.large) == [1600, 800] && Self.size(picture.small) == [480, 240])
        #expect(SharedPicture(URL.temporaryDirectory.appending(path: "none.jpg")) == nil)

        let item = SharedItem(picture: picture, why: "Light over the bay\nand calm")
        #expect(item.name == "Light over the bay and calm")
        #expect(item.values == ["why": "Light over the bay\nand calm", "width": "240", "height": "144"])
        #expect(SharedItem(picture: picture, why: " ").values["why"] == nil)
        try queue.keep(item, picture: picture)
        server.set { $0.line = .down }
        #expect(await queue.sendAll(to: server.store()).isEmpty)
        #expect(queue.items() == [item])
        server.set { $0.line = .up }
        #expect(await queue.sendAll(to: server.store()).isEmpty)
        #expect(server.record(item.id.uuidString.lowercased())?.fields["picture"] == "picture-1")
        #expect(server.state.withLock { $0.pictures["picture-1"] } == picture.large)
        #expect(try FileManager.default.contentsOfDirectory(atPath: queue.folder.path).isEmpty)
    }

    private static func photo(width: Int, height: Int) throws -> Data {
        let paper = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        paper.setFillColor(CGColor(srgbRed: 0.1, green: 0.5, blue: 0.6, alpha: 1))
        paper.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        let data = NSMutableData(), file = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(file, try #require(paper.makeImage()), nil)
        #expect(CGImageDestinationFinalize(file))
        return data as Data
    }
    private static func size(_ data: Data) -> [Int] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [] }
        return [image.width, image.height]
    }
}
