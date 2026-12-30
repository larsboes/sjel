import AppKit
import SjelKit
import SwiftUI
import Synchronization
import Testing
@testable import Sjel

/// Invented mails only. `mail-triage` stays out: `MailTool` answers with its sample file and remembers what the page asked for.
@MainActor struct MailReviewTests {
    /// Stands in for `mail-triage`.
    final class Desk: Sendable {
        let calls = Mutex<[[String]]>([])
        /// The next answer to `apply`, instead of moving everything.
        let answer = Mutex<Result<Data, MailProblem>?>(nil)
        let queue: Result<Data, MailProblem>

        init(_ queue: Result<Data, MailProblem>) { self.queue = queue }
        var tool: MailTool {
            MailTool { arguments in
                self.calls.withLock { $0.append(arguments) }
                if arguments[0] == "queue" { return self.queue }
                if let answer = self.answer.withLock({ value in defer { value = nil }; return value }) { return answer }
                let ids = arguments.indices.filter { arguments[$0] == "--message" }.map { "\"\(arguments[$0 + 1])\"" }
                return .success(Data("{\"changed\": [\(ids.joined(separator: ","))], \"error\": null}".utf8))
            }
        }
        var moves: [String] { calls.withLock { $0.filter { $0[0] == "apply" }.map { "\($0[1]) \($0[3])" } } }
    }

    static var sample: Data {
        get throws { try Data(contentsOf: TestPaths.repo.appending(path: "mail-triage/tests/sample-queue.json")) }
    }

    @MainActor struct Setup {
        let review: MailReview
        let desk: Desk
        let books: PlanBooks
        let vault: URL
        func mail(_ words: String) throws -> ReviewMail { try #require(review.mails.first { $0.subject.contains(words) }) }
        var inbox: String { get throws { try String(contentsOf: vault.appending(path: VaultCapture.inboxNote), encoding: .utf8) } }
    }

    static func setup(_ queue: Result<Data, MailProblem>? = nil, records: [RecordKind: [SharedRecord]] = [:], send: RecordStore.Send? = nil) throws -> Setup {
        let folder = URL.temporaryDirectory.appending(path: "MailReviewTests-\(UUID())")
        let note = folder.appending(path: VaultCapture.inboxNote)
        try FileManager.default.createDirectory(at: note.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# Inbox\n".write(to: note, atomically: true, encoding: .utf8)
        let store = RecordStore(server: URL(string: "https://sjel.example")!, folder: folder.appending(path: "records"), send: send ?? PlanSample.send(records))
        let books = PlanBooks(store), desk = Desk(try queue ?? .success(sample))
        let review = MailReview(tool: desk.tool, books: books) { try VaultCapture.captureToInbox($0, vaultRoot: folder) }
        return Setup(review: review, desk: desk, books: books, vault: folder)
    }

    @Test func readsNothingBeforeTheClick() async throws {
        let made = try Self.setup()
        #expect(made.review.phase == .idle && made.desk.calls.withLock(\.isEmpty))
        await made.review.load()
        #expect(made.desk.calls.withLock { $0 } == [["queue", "--from-gmail", "20"]])
        #expect(made.review.phase == .loaded && made.review.mails.count == 9)
        #expect(made.review.groups.map(\.group) == [.save, .look, .archive] && made.review.groups.map(\.mails.count) == [5, 2, 2])
        #expect(made.review.selection == made.review.groups[0].mails[0].id)
    }

    @Test func aTestVaultNeverReachesGmail() async {
        guard ProcessInfo.processInfo.environment["SJEL_VAULT"]?.isEmpty == false else { return }
        #expect(await MailTool.live.run(["queue"]) == .failure(.failed("An app with a test vault reads no mail.")))
    }

    @Test func archiveWaitsForTheResultAndUndoTakesBothBack() async throws {
        let made = try Self.setup(), review = made.review
        await review.load()
        let mail = try made.mail("form for berth 12")
        #expect(!review.canArchive(mail) && review.trashBlock(mail) != nil)
        await review.archive(mail)
        #expect(made.desk.moves.isEmpty && review.problem != nil, "nothing moves before the result is safe")

        await review.save(mail)
        let task = try #require(made.books.tasks.records.first)
        #expect(task.name == "Action required: form for berth 12" && task.fields["url"]?.text == mail.link.absoluteString && task.fields["due"]?.text == "2027-01-05")
        #expect(review.saved[mail.id] == "Task" && !review.canSave(mail) && review.canArchive(mail))
        review.selection = mail.id
        await review.archive(mail)
        #expect(made.desk.moves == ["archive t2"] && !review.order.contains(mail) && review.selection != mail.id && review.selection != nil)

        await review.undo()
        #expect(made.desk.moves == ["archive t2", "inbox t2"] && review.selected == mail && made.books.tasks.records.count == 1)
        await review.undo()
        #expect(made.books.tasks.records.isEmpty && review.saved.isEmpty && review.steps.isEmpty && review.canSave(mail))
    }

    @Test func eachKindGoesToItsHomeWithALinkToTheMail() async throws {
        let made = try Self.setup(), review = made.review
        await review.load()
        for words in ["Tide & Salt", "Order confirmation", "Lumen Bay to Salt Coast", "whitepaper"] { await review.save(try made.mail(words)) }
        #expect(review.problem == nil)
        let event = try #require(made.books.events.records.first)
        #expect(event.fields["day"]?.text == "2027-01-09" && event.fields["time"]?.text == "20:00" && event.fields["venue"]?.text == "Pier Hall, Lumen Bay")
        #expect(event.fields["price"]?.text == "24.50 EUR" && event.fields["url"]?.text == "https://mail.google.com/mail/#all/t1" && event.fields["verdict"] == nil)
        let item = try #require(made.books.items.records.first)
        #expect(item.name == "Storm lantern, brass" && item.fields["price_eur"]?.text == "44.80" && item.fields["purchased_at"]?.text == "2026-12-27")
        #expect(item.fields["status"]?.text == "owned" && item.text == "[Mail](https://mail.google.com/mail/#all/t3)")
        let booking = try #require(made.books.tasks.records.first)
        #expect(booking.name.hasPrefix("Add to the trip: ") && booking.fields["due"]?.text == "2027-02-14")
        #expect(booking.fields["summary"]?.text == "2027-02-14 · 09:05 · Pier 3, Lumen Bay · 58.00 EUR")
        #expect(try made.inbox.contains("- The lighthouse whitepaper is here ([Mail](https://mail.google.com/mail/#all/t5))"))
        // A note is only in the vault. The undo says so once and then reaches the step before.
        await review.undo()
        #expect(review.problem != nil && review.steps.count == 3)
        await review.undo()
        #expect(made.books.tasks.records.isEmpty)
    }

    @Test func theFormKeepsWhatTheOwnerChanged() async throws {
        let made = try Self.setup(), review = made.review
        await review.load()
        let mail = try made.mail("Tide & Salt")
        review.selection = mail.id
        await review.choose(.task)
        #expect(review.forms[mail.id]?.result == .task && review.saved.isEmpty, "the first press only shows the form")
        review.forms[mail.id]?.draft?.name = "Ask Mara about [tickets]"
        review.forms[mail.id]?.result = .event
        await review.choose(.task)
        await review.choose(.task)
        #expect(made.books.tasks.records.map(\.name) == ["Ask Mara about tickets"] && made.books.events.records.isEmpty)
        #expect(MailReview.group(mail) == .save, "the mail keeps its place in the list")
    }

    @Test func keepAndTrash() async throws {
        let made = try Self.setup(), review = made.review
        await review.load()
        let photos = try made.mail("Photos"), jobs = try made.mail("12 new jobs"), paper = try made.mail("whitepaper")
        review.keep(photos)
        #expect(review.decisions[photos.id] == .kept && made.desk.moves.isEmpty)
        await review.undo()
        #expect(review.selected == photos)
        await review.trash(photos)
        #expect(made.desk.moves.isEmpty && review.problem == "It has a star or an own message")
        #expect(review.trashBlock(paper) != nil)
        await review.save(paper)
        #expect(review.trashBlock(paper) == nil, "the source is saved")
        await review.trash(jobs)
        await review.undo()
        #expect(made.desk.moves == ["trash t8", "untrash t8"] && review.selected == jobs)
    }

    @Test func aFailureKeepsTheMail() async throws {
        let made = try Self.setup(), review = made.review
        await review.load()
        let jobs = try made.mail("12 new jobs")
        made.desk.answer.withLock { $0 = .failure(.offline) }
        await review.archive(jobs)
        #expect(review.order.contains(jobs) && review.steps.isEmpty && review.problem == MailProblem.offline.message)
        await review.archive(jobs)
        made.desk.answer.withLock { $0 = .failure(.offline) }
        await review.undo()
        #expect(!review.order.contains(jobs) && review.steps.count == 1, "the undo can be tried again")
        await review.undo()
        #expect(review.order.contains(jobs) && review.steps.isEmpty)
    }

    /// No answer and no copy of the records: nothing counts as saved, so the mail stays.
    @Test func withoutTheRecordsNothingIsSaved() async throws {
        let made = try Self.setup(send: { _ in throw URLError(.notConnectedToInternet) }), review = made.review
        await review.load()
        let mail = try made.mail("form for berth 12")
        await review.save(mail)
        #expect(review.saved.isEmpty && !review.canArchive(mail) && review.problem == RecordStore.Failure.unreachable.localizedDescription)
    }

    @Test func aMailWithARecordIsNotSavedTwice() async throws {
        let known = PlanSample.record(1, "Send the form", ["url": "https://mail.google.com/mail/#all/t2"])
        let made = try Self.setup(records: [.tasks: [known]])
        await made.review.load()
        let mail = try made.mail("form for berth 12")
        #expect(made.review.saved == [mail.id: "Task"] && made.review.canArchive(mail) && !made.review.canSave(mail))
    }

    @Test func namesWhyGmailGaveNothing() {
        func output(_ code: Int32, _ stdout: String, _ stderr: String = "") -> Result<Data, MailProblem> { MailTool.interpret(.init(exitCode: code, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8))) }
        #expect(output(3, #"{"error": {"kind": "access", "message": "Sign in first."}}"#) == .failure(.access("Sign in first.")))
        #expect(output(3, #"{"error": {"kind": "offline", "message": "x"}}"#) == .failure(.offline))
        #expect(output(2, "", "usage: x\nmail-triage: error: no sender rules in /sample") == .failure(.failed("no sender rules in /sample")))
        #expect(output(0, "{}") == .success(Data("{}".utf8)))
    }

    // MARK: Pictures

    /// Set `TEST_RUNNER_SJEL_SNAPSHOT_DIR` to keep the images.
    @Test(arguments: [ColorScheme.light, .dark]) func drawsThePage(_ scheme: ColorScheme) async throws {
        let full = try Self.setup(), review = full.review
        try await draw(review, "mail-start", scheme)
        await review.load()
        try await draw(review, "mail-event", scheme)
        for (words, name) in [("form for berth", "mail-task"), ("Order", "mail-gear"), ("Booking", "mail-booking"), ("security code", "mail-hidden"), ("12 new jobs", "mail-archive")] {
            review.selection = try full.mail(words).id
            try await draw(review, name, scheme)
        }
        review.selection = try full.mail("form for berth").id
        await review.save(try full.mail("form for berth"))
        try await draw(review, "mail-saved", scheme)
        review.selection = try full.mail("Tide & Salt").id
        try await draw(review, "mail-narrow", scheme, width: 760)
        let slow = MailReview(tool: MailTool { _ in try? await Task.sleep(for: .seconds(60)); return .failure(.offline) }, books: full.books) { _ in }
        let loading = Task { await slow.load() }
        while slow.phase != .loading { await Task.yield() }
        try await draw(slow, "mail-loading", scheme)
        loading.cancel()
        for (name, answer) in [("mail-empty", Result<Data, MailProblem>.success(Data(#"{"mails": []}"#.utf8))), ("mail-offline", .failure(.offline)), ("mail-no-access", .failure(.access("invalid_grant: the sign-in has expired")))] {
            let made = try Self.setup(answer)
            await made.review.load()
            try await draw(made.review, name, scheme)
        }
    }

    /// Stands on the backdrop with clear cards, as in the real window.
    private func draw(_ review: MailReview, _ name: String, _ scheme: ColorScheme, width: CGFloat = 1060) async throws {
        let page = MailReviewView(review: review, hour: 14) {}
            .frame(height: 760)
            .environment(\.sjelCardOpacity, scheme == .dark ? 0.2 : 0.5)
            .background { SjelBackdropView(hour: 14, minute: 0).opacity(0.45) }
            // The color of the app is in its asset catalog, and the test bundle has none.
            .accentColor(SjelAccentPreset.teal.color(for: scheme))
        let image = try #require(await SecurityViewSnapshotTests.render(page, width: width, scheme: scheme))
        #expect(TodaySnapshotTests.colors(in: image) > 8, "\(name) is empty")
        try TodaySnapshotTests.save(image, as: "\(name)-\(scheme == .dark ? "dark" : "light")")
    }
}
