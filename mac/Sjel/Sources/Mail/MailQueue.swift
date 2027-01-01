import Foundation
import SjelKit

/// One thread of the inbox, as `mail-triage queue` prepares it. `mail-triage/README.md#mail-review` owns the format.
struct ReviewMail: Decodable, Equatable, Identifiable, Sendable {
    enum Proposal: String, Decodable, Sendable { case keep, review, file, archive }

    /// What the rules could read. A field that they could not read is nil.
    struct Suggestion: Decodable, Equatable, Sendable {
        let kind: MailResult
        let name: String
        let day, time, place, amount, currency: String?
        /// What a trip needs of a booking. Nil for another kind.
        let booking: Booking?
    }
    struct Booking: Decodable, Equatable, Sendable {
        let mode, number, name, from, to, address, day, time, endDay, endTime, reference: String?
    }

    /// The thread in Gmail.
    let id: String
    /// The messages of the thread that are in the inbox. An action moves only these.
    let messageIds: [String]
    let sender, address, subject: String
    let date: Date
    let link: URL
    let proposal: Proposal
    let reason: String
    /// Plain text. A link in it is only the name of its host.
    let preview: String
    /// A login mail or a code. Sjel shows no text of it and suggests nothing.
    let isHidden: Bool
    let suggestion: Suggestion?
    /// Why this mail cannot go to the Trash from here.
    let trashBlocked: String?
    /// The Trash is possible after something was saved.
    let trashAfterSaving: Bool

    static func decode(_ data: Data) throws -> [ReviewMail] {
        struct Queue: Decodable { let mails: [ReviewMail] }
        let decoder = JSONDecoder()
        (decoder.keyDecodingStrategy, decoder.dateDecodingStrategy) = (.convertFromSnakeCase, .iso8601)
        return try decoder.decode(Queue.self, from: data).mails
    }
}

/// What a mail can become.
enum MailResult: String, Decodable, CaseIterable, Identifiable, Sendable {
    case task, event, gear, booking, note, none

    var id: Self { self }
    var title: String { self == .none ? "Nothing" : rawValue.capitalized }
    var symbol: String {
        switch self {
        case .task: "checkmark.circle"
        case .event: "ticket"
        case .gear: "tshirt"
        case .booking: "suitcase"
        case .note: "note.text"
        case .none: "minus.circle"
        }
    }
    /// The records that take it. A booking that goes to no trip waits as a task.
    var kind: RecordKind? {
        switch self {
        case .task, .booking: .tasks
        case .event: .events
        case .gear: .items
        case .note, .none: nil
        }
    }
    /// The fields that the page shows. The others can follow on the page of the record.
    var fields: [RecordField] {
        let names = switch self {
        case .task: ["due", "priority", "project"]
        case .event: ["day", "time", "venue", "price"]
        case .gear: ["category", "brand", "price_eur", "purchased_at"]
        case .booking: ["due", "summary"]
        case .note, .none: [String]()
        }
        return names.compactMap { name in kind?.fields.first { $0.name == name } }
    }
}

/// The form of one mail. Each kind keeps its own input, so a look at another kind loses nothing.
struct MailForm: Equatable {
    /// Where a booking goes.
    enum Home: Hashable { case trip(BookingTrip.ID), task }

    var result: MailResult
    var note: String
    var booking = BookingDraft()
    /// What the owner chose. Nil follows the days of the trips.
    var home: Home?
    /// The day that the rules read.
    let readDay: String
    private var drafts: [MailResult: RecordDraft] = [:]

    init(_ mail: ReviewMail) {
        let found = mail.suggestion
        result = found?.kind ?? .none
        note = found?.name ?? mail.subject
        let link = RecordValue.text(mail.link.absoluteString), name = found?.name ?? mail.subject
        let price = [found?.amount, found?.currency].compactMap(\.self).joined(separator: " ")
        func values(_ pairs: [String: String?]) -> [String: RecordValue] { pairs.compactMapValues { $0.flatMap { $0.isEmpty ? nil : .text($0) } } }

        drafts[.task] = RecordDraft(.tasks, name: name, values: values(["due": found?.day]).merging(["url": link]) { $1 })
        drafts[.booking] = RecordDraft(.tasks, name: "Add to the trip: \(name)", values: values([
            "due": found?.day,
            "summary": [found?.day, found?.time, found?.place, price].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
        ]).merging(["url": link]) { $1 })
        drafts[.event] = RecordDraft(.events, name: name, values: values(["day": found?.day, "time": found?.time, "venue": found?.place, "price": price]).merging(["url": link]) { $1 })
        if let read = found?.booking {
            booking.mode = read.mode.flatMap(BookingDraft.Mode.init)
            (booking.number, booking.from, booking.to, booking.address) = (read.number ?? "", read.from ?? "", read.to ?? "", read.address ?? "")
            (booking.day, booking.time, booking.endDay, booking.endTime) = (read.day ?? "", read.time ?? "", read.endDay ?? "", read.endTime ?? "")
            (booking.reference, booking.name) = (read.reference ?? "", read.name ?? "")
        } else {
            (booking.day, booking.time) = (found?.day ?? "", found?.time ?? "")
        }
        readDay = booking.day
        (booking.amount, booking.currency) = (found?.amount ?? "", found?.currency ?? "")
        // An item has a field for the shop and none for a mail, so the link goes into its text.
        drafts[.gear] = RecordDraft(.items, name: name, text: "[Mail](\(mail.link.absoluteString))", values: values([
            "status": "owned", "price_eur": found?.currency == "EUR" ? found?.amount : nil, "purchased_at": PlanDate.text(day: mail.date)
        ]))
    }

    /// The input of the chosen kind. Nil for a note and for nothing.
    var draft: RecordDraft? {
        get { drafts[result] }
        set { drafts[result] = newValue }
    }

    var canSave: Bool {
        switch result {
        case .none: false
        case .note: !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default: draft?.canSave == true
        }
    }
}

/// Why Gmail gave nothing. The page explains each kind in its own words.
enum MailProblem: Error, Equatable {
    /// `uv` or `gwscli` is not installed.
    case missing(String)
    case access(String)
    case offline
    case failed(String)

    var message: String {
        switch self {
        case .missing(let text), .access(let text), .failed(let text): text
        case .offline: "Gmail does not answer. Check the connection."
        }
    }
}

/// Runs `mail-triage`, the only way of this page to Gmail. Tests replace `run`.
struct MailTool: Sendable {
    var run: @Sendable ([String]) async -> Result<Data, MailProblem>

    static let live = authorized(session: .shared) { arguments, input in
        guard let uv = SjelPaths.uv else { return .failure(.missing("uv is not installed (brew install uv).")) }
        let folder = SjelPaths.repoRoot.appending(path: "mail-triage").path
        let environment = ["HOME": URL.homeDirectory.path, "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
                           "GWSCLI_TELEMETRY_ENABLED": "false"]
        return await Task.detached(priority: .userInitiated) {
            do {
                let output = try Subprocess.run(uv, arguments: ["run", "--locked", "--quiet", "--directory", folder,
                                                               "mail-triage", "--gmail-token-stdin"] + arguments,
                                                environment: environment, input: input)
                return interpret(output)
            } catch { return .failure(.failed("Couldn’t run the mail tool.")) }
        }.value
    }

    static func authorized(session: GmailSession,
                           invoke: @escaping @Sendable ([String], Data) async -> Result<Data, MailProblem>) -> MailTool {
        MailTool { arguments in
            do {
                if arguments == ["connection"] {
                    struct Account: Encodable { let state: String, account: String? }
                    let email = try await session.account()
                    return .success(try JSONEncoder().encode(Account(state: email == nil ? "access" : "unchecked", account: email)))
                }
                let token = try await session.accessToken()
                let result = await invoke(arguments, Data(token.utf8))
                // Never replay a mail action, even when a grant has expired.
                if case .failure(.access) = result { await session.invalidate(token) }
                if arguments.first == "apply", case .success(let data) = result,
                   let moved = try? JSONDecoder().decode(Moved.self, from: data), moved.error != nil {
                    await session.invalidate(token)
                }
                if arguments == ["connection", "--check"], case .success(let data) = result {
                    struct Answer: Decodable { let state: String }
                    if try JSONDecoder().decode(Answer.self, from: data).state == "access" { await session.invalidate(token) }
                }
                return result
            } catch GmailSession.Failure.offline { return .failure(.offline) }
            catch let failure as GmailSession.Failure {
                return .failure(.access(failure.localizedDescription))
            } catch { return .failure(.failed("Couldn’t read the Gmail connection.")) }
        }
    }

    static func interpret(_ output: Subprocess.Output) -> Result<Data, MailProblem> {
        if output.exitCode == 0 { return .success(output.stdout) }
        struct Answer: Decodable {
            struct Problem: Decodable { let kind, message: String }
            let error: Problem
        }
        if let problem = try? JSONDecoder().decode(Answer.self, from: output.stdout).error {
            return switch problem.kind {
            case "missing": .failure(.missing("\(problem.message) Run brew install --cask gwscli."))
            case "access": .failure(.access(problem.message))
            case "offline": .failure(.offline)
            default: .failure(.failed(problem.message))
            }
        }
        let line = output.stderrText.split(separator: "\n").last.map { String($0.trimmingPrefix("mail-triage: error: ").prefix(200)) }
        return .failure(.failed(line ?? "mail-triage exited with \(output.exitCode)."))
    }

    func queue(_ threads: Int) async -> Result<[ReviewMail], MailProblem> {
        await run(["queue", "--from-gmail", String(threads)]).flatMap { data in
            (try? ReviewMail.decode(data)).map(Result.success) ?? .failure(.failed("mail-triage printed an unknown format."))
        }
    }

    enum Move: String, Sendable {
        case archive, inbox, trash, untrash
        var back: Move { self == .trash ? .untrash : .inbox }
    }
    /// The messages that moved, and what stopped the others.
    struct Moved: Decodable, Equatable, Sendable {
        let changed: [String]
        let error: String?
    }

    func move(_ move: Move, thread: String, messages: [String]) async throws(MailProblem) -> Moved {
        var arguments = ["apply", move.rawValue, "--thread", thread] + messages.flatMap { ["--message", $0] }
        if move == .archive || move == .inbox { arguments.append("--approve-inbox-once") }
        let data = try await run(arguments).get()
        guard let moved = try? JSONDecoder().decode(Moved.self, from: data) else { throw .failed("mail-triage printed an unknown format.") }
        return moved
    }
}
