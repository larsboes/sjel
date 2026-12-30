import Foundation
import Testing
@testable import SjelKit

@Suite struct SharedItemTests {
    private let link = URL(string: "https://example.com/tide")!
    private func queue() -> SharedItemQueue { SharedItemQueue(folder: .temporaryDirectory.appending(path: "shared-\(UUID().uuidString)")) }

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
}
