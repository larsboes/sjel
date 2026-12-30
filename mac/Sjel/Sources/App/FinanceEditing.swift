import Foundation
import Observation
import SjelKit

/// `finance edit payments --json`. By default only the payments without a category, largest first.
struct FinancePayments: Decodable, Equatable, Sendable {
    struct Merchant: Decodable, Equatable, Sendable {
        /// The payments that a change for the whole merchant would sort, this one included.
        let count: Int
        let totalEur: String
    }

    struct Payment: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let date: String
        let description: String
        let account: String
        /// The name in the accounts file. Nil when the file does not list the account.
        let accountName: String?
        let amountEur: String
        let category: String
        let uncategorized: Bool
        /// Nil when no safe rule fits the merchant.
        let merchant: String?
        let sameMerchant: Merchant

        var isIncoming: Bool { !amountEur.hasPrefix("-") }
        var accountTitle: String { accountName ?? FinanceCategory.account(account) }
        /// The merchant, when a change can cover more than this payment.
        var sharedMerchant: String? { sameMerchant.count > 1 ? merchant : nil }

        func matches(_ search: String) -> Bool {
            let search = search.trimmingCharacters(in: .whitespaces)
            return search.isEmpty || [description, account, accountTitle, FinanceCategory.title(category), amountEur, euros(amountEur)].contains { $0.localizedStandardContains(search) }
        }
    }

    let categories: [String]
    let payments: [Payment]

    static func decode(_ data: Data) throws -> FinancePayments { try FinanceCLI.decoder.decode(FinancePayments.self, from: data) }

    /// The spending without a category, as a positive amount.
    var unsortedSpending: String {
        let total = payments.filter { $0.uncategorized && !$0.isIncoming }.compactMap { Decimal(string: $0.amountEur) }.reduce(0, +)
        return "\(abs(total))"
    }
}

/// `finance edit values --json`: what the owner can edit besides payments.
struct FinanceValues: Decodable, Equatable, Sendable {
    struct Rules: Decodable, Equatable, Sendable {
        let limitPct: String?
        let reserveEur: String?
        let keepEur: String?
    }

    struct Pending: Decodable, Equatable, Sendable, Identifiable {
        let index: Int
        let name: String
        let amountEur: String
        var id: Int { index }
    }

    struct Step: Decodable, Equatable, Sendable {
        let position: Int
        let step: Int
        let name: String
        let when: FinanceGuide.Step.When
        let priceEur: String
        let quantity: String?
        let state: FinanceGuide.Step.State
    }

    struct Account: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        let valueEur: String
        let asOf: String
    }

    let rules: Rules?
    let pending: [Pending]
    let steps: [Step]
    let accounts: [Account]

    static func decode(_ data: Data) throws -> FinanceValues { try FinanceCLI.decoder.decode(FinanceValues.self, from: data) }

    /// The editable form of a step on the page. Nil when the two lists do not agree, so no edit reaches another step.
    func step(_ index: Int, of position: FinanceGuide.Position) -> Step? {
        let found = steps.filter { $0.name == position.name && $0.step == index }
        guard found.count == 1, position.steps.indices.contains(index) else { return nil }
        let shown = position.steps[index]
        let agrees = found[0].when == shown.when && Decimal(string: found[0].priceEur) == Decimal(string: shown.priceEur)
        return agrees ? found[0] : nil
    }
}

/// One operation of `finance edit apply`.
enum FinanceChange: Encodable, Equatable, Sendable {
    enum Scope: String, Encodable, Sendable { case one, merchant }

    case category(id: String, category: String, scope: Scope)
    case rules(limitPct: String? = nil, reserveEur: String? = nil, keepEur: String? = nil)
    case addPending(name: String, amountEur: String)
    case removePending(index: Int, name: String)
    /// The name and the direction let the command refuse a list that changed.
    case step(FinanceValues.Step, priceEur: String? = nil, quantity: String? = nil, state: FinanceGuide.Step.State? = nil)
    case accountValue(id: String, valueEur: String, asOf: String)
    /// What a security is. Nil leaves the value as it is.
    case instrument(isin: String, class: String? = nil, terPct: String? = nil, currency: String? = nil)

    private enum Key: String, CodingKey {
        case op, id, category, scope, name, index, position, step, when, quantity, state, isin, `class`, currency
        case limitPct = "limit_pct", reserveEur = "reserve_eur", keepEur = "keep_eur", amountEur = "amount_eur"
        case priceEur = "price_eur", valueEur = "value_eur", asOf = "as_of", terPct = "ter_pct"
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        switch self {
        case .category(let id, let category, let scope):
            try c.encode("category", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(category, forKey: .category)
            try c.encode(scope, forKey: .scope)
        case .rules(let limit, let reserve, let keep):
            try c.encode("rules", forKey: .op)
            try c.encodeIfPresent(limit, forKey: .limitPct)
            try c.encodeIfPresent(reserve, forKey: .reserveEur)
            try c.encodeIfPresent(keep, forKey: .keepEur)
        case .addPending(let name, let amount):
            try c.encode("pending_add", forKey: .op)
            try c.encode(name, forKey: .name)
            try c.encode(amount, forKey: .amountEur)
        case .removePending(let index, let name):
            try c.encode("pending_remove", forKey: .op)
            try c.encode(index, forKey: .index)
            try c.encode(name, forKey: .name)
        case .step(let step, let price, let quantity, let state):
            try c.encode("step", forKey: .op)
            try c.encode(step.position, forKey: .position)
            try c.encode(step.step, forKey: .step)
            try c.encode(step.name, forKey: .name)
            try c.encode(step.when.rawValue, forKey: .when)
            try c.encodeIfPresent(price, forKey: .priceEur)
            try c.encodeIfPresent(quantity, forKey: .quantity)
            try c.encodeIfPresent(state?.rawValue, forKey: .state)
        case .accountValue(let id, let value, let day):
            try c.encode("account_value", forKey: .op)
            try c.encode(id, forKey: .id)
            try c.encode(value, forKey: .valueEur)
            try c.encode(day, forKey: .asOf)
        case .instrument(let isin, let name, let cost, let currency):
            try c.encode("instrument", forKey: .op)
            try c.encode(isin, forKey: .isin)
            try c.encodeIfPresent(name, forKey: .class)
            try c.encodeIfPresent(cost, forKey: .terPct)
            try c.encodeIfPresent(currency, forKey: .currency)
        }
    }

    static func input(_ changes: [FinanceChange]) throws -> Data {
        try JSONEncoder().encode(["changes": changes])
    }
}

/// `finance edit apply --json`.
struct FinanceEditResult: Decodable, Equatable, Sendable {
    /// Nil when the files already had these values.
    let changeId: String?
    let changedRows: Int
    let addedRules: Int

    static func decode(_ data: Data) throws -> FinanceEditResult { try FinanceCLI.decoder.decode(FinanceEditResult.self, from: data) }
}

/// `finance edit history --json`, newest first.
struct FinanceHistory: Decodable, Equatable, Sendable {
    struct Entry: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let kind: String
        let label: String
        let at: String
        let undone: Bool
        let canUndo: Bool

        var time: String {
            guard let date = try? Date(at, strategy: .iso8601) else { return at }
            return date.formatted(date: .abbreviated, time: .shortened)
        }
    }

    let changes: [Entry]

    static func decode(_ data: Data) throws -> FinanceHistory { try FinanceCLI.decoder.decode(FinanceHistory.self, from: data) }
}

/// `finance edit undo ID --json`.
struct FinanceUndo: Decodable, Equatable, Sendable {
    let id: String
    let label: String

    static func decode(_ data: Data) throws -> FinanceUndo { try FinanceCLI.decoder.decode(FinanceUndo.self, from: data) }
}

/// `finance proposals reject ID --json`.
struct FinanceRejection: Decodable, Equatable, Sendable {
    let changeId: String?

    static func decode(_ data: Data) throws -> FinanceRejection { try FinanceCLI.decoder.decode(FinanceRejection.self, from: data) }
}

/// Categories as the owner reads and types them. The ledger writes `expenses:food:groceries`.
enum FinanceCategory {
    private static let roots = ["expenses", "income", "transfers", "equity"]

    /// "Food: Groceries". The other roots stay visible, as in "Income: Salary".
    static func title(_ path: String) -> String {
        var parts = path.split(separator: ":").map(String.init)
        if parts.count > 1, parts[0] == roots[0] { parts.removeFirst() }
        return parts.map(words).joined(separator: ": ")
    }

    /// The last part of a ledger account. A short name is an abbreviation, such as ING.
    static func account(_ path: String) -> String {
        let name = path.split(separator: ":").last.map(String.init) ?? path
        return name.count <= 3 ? name.uppercased() : words(name)
    }

    /// The ledger path of a typed category. Without a root it is spending, or income for incoming money. Nil when a part has other signs.
    static func path(typed: String, isIncoming: Bool) -> String? {
        var parts = typed.precomposedStringWithCanonicalMapping.lowercased().split(separator: ":", omittingEmptySubsequences: false).map {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: "-")
        }
        if !roots.contains(parts[0]) { parts.insert(isIncoming ? roots[1] : roots[0], at: 0) }
        guard parts.count > 1, parts.dropFirst().allSatisfy(isValid) else { return nil }
        return parts.joined(separator: ":")
    }

    private static func isValid(_ part: String) -> Bool {
        part.split(omittingEmptySubsequences: false) { "-_".contains($0) }.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber } }
    }

    private static func words(_ part: String) -> String {
        let text = part.replacing("-", with: " ").replacing("_", with: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// A calendar day as the command writes it.
enum FinanceDay {
    private static let style = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
    static func text(_ date: Date) -> String { date.formatted(style) }
    static func date(_ key: String?) -> Date? { key.flatMap { try? Date($0, strategy: style) } }
}

/// The figures that a change can move.
enum FinanceEffect: Sendable { case payments, rules, accounts, instruments, everything }

/// The one form or list in front of the Finance page.
enum FinanceSheet: Identifiable, Equatable {
    case inbox, history, bill
    case payment(FinancePayments.Payment)
    case rules(FinanceValues.Rules)
    case step(FinanceValues.Step)
    case account(FinanceValues.Account, isDebt: Bool)
    case instrument(FinanceTargets.Holding, classes: [String])

    var id: String {
        switch self {
        case .inbox: "inbox"
        case .history: "history"
        case .bill: "bill"
        case .payment(let payment): "payment-\(payment.id)"
        case .rules: "rules"
        case .step(let step): "step-\(step.position)-\(step.step)"
        case .account(let account, _): "account-\(account.id)"
        case .instrument(let holding, _): "instrument-\(holding.isin)"
        }
    }
}

/// Saves the owner's changes and takes files in, one at a time. The command checks and writes. Nothing here is logged or kept.
@MainActor @Observable
final class FinanceEditor {
    struct Client: Sendable {
        typealias Answer<Value> = Result<Value, FinanceCLIError>
        var payments: @Sendable (_ all: Bool) async -> Answer<FinancePayments>
        var values: @Sendable () async -> Answer<FinanceValues>
        var history: @Sendable () async -> Answer<FinanceHistory>
        var apply: @Sendable (_ input: Data) async -> Answer<FinanceEditResult>
        var inbox: @Sendable (_ input: Data) async -> Answer<FinanceInbox>
        var undo: @Sendable (_ id: String) async -> Answer<FinanceUndo>
        var proposals: @Sendable () async -> Answer<FinanceProposals>
        /// `seen` names the content that the owner saw, so another one is refused.
        var accept: @Sendable (_ id: String, _ seen: String) async -> Answer<FinanceEditResult>
        var reject: @Sendable (_ id: String) async -> Answer<FinanceRejection>

        static let live = Client(
            payments: { all in await FinanceCLI.load(["edit", "payments", "--json"] + (all ? ["--all"] : []), decode: FinancePayments.decode) },
            values: { await FinanceCLI.load(["edit", "values", "--json"], decode: FinanceValues.decode) },
            history: { await FinanceCLI.load(["edit", "history", "--json"], decode: FinanceHistory.decode) },
            apply: { await FinanceCLI.load(["edit", "apply", "--json"], input: $0, decode: FinanceEditResult.decode) },
            inbox: { await FinanceCLI.load(["inbox", "--apply", "--json"], input: $0, decode: FinanceInbox.decode) },
            undo: { await FinanceCLI.load(["edit", "undo", $0, "--json"], decode: FinanceUndo.decode) },
            proposals: { await FinanceCLI.load(["proposals", "list", "--json"], decode: FinanceProposals.decode) },
            accept: { await FinanceCLI.load(["proposals", "accept", $0, "--seen", $1, "--json"], decode: FinanceEditResult.decode) },
            reject: { await FinanceCLI.load(["proposals", "reject", $0, "--json"], decode: FinanceRejection.decode) }
        )

        /// For a store that only reads, as in a test. It never starts a process.
        static let unavailable: Client = {
            let failure = FinanceCLIError.failed("Editing is not available.")
            return Client(payments: { _ in .failure(failure) }, values: { .failure(failure) }, history: { .failure(failure) },
                          apply: { _ in .failure(failure) }, inbox: { _ in .failure(failure) }, undo: { _ in .failure(failure) },
                          proposals: { .success(FinanceProposals(proposals: [])) }, accept: { _, _ in .failure(failure) }, reject: { _ in .failure(failure) })
        }()
    }

    /// What changed last, or why an undo failed.
    struct Notice: Equatable {
        let text: String
        var undoID: String?
        var isError = false
    }

    /// The payments without a category.
    let openPayments: FinanceFeed<FinancePayments>
    let allPayments: FinanceFeed<FinancePayments>
    let values: FinanceFeed<FinanceValues>
    let history: FinanceFeed<FinanceHistory>
    /// What agents propose.
    let proposals: FinanceFeed<FinanceProposals>

    var sheet: FinanceSheet?
    var isChoosingFiles = false
    private(set) var isWriting = false
    private(set) var notice: Notice?
    private(set) var intake: FinanceIntake?

    /// Set by the store that owns this editor.
    @ObservationIgnored var refreshStore: ((FinanceEffect) async -> Void)?
    /// The refresh of the other cards after the last change. The controls do not wait for it.
    @ObservationIgnored private(set) var refreshing: Task<Void, Never>?
    @ObservationIgnored private var effects: [String: FinanceEffect] = [:]
    private let client: Client

    init(client: Client) {
        self.client = client
        openPayments = FinanceFeed { await client.payments(false) }
        allPayments = FinanceFeed { await client.payments(true) }
        values = FinanceFeed { await client.values() }
        history = FinanceFeed { await client.history() }
        proposals = FinanceFeed { await client.proposals() }
    }

    /// Loads what the controls of a tab need.
    func load(for tab: FinanceTab, maxAge: TimeInterval = FinanceOverviewStore.todayMaxAge) async {
        switch tab {
        case .spending: await openPayments.refresh(ifOlderThan: maxAge)
        case .accounts, .investments, .plan: await values.refresh(ifOlderThan: maxAge)
        case .overview: await proposals.refresh(ifOlderThan: maxAge)
        case .taxes: break
        }
    }

    /// Saves all changes or none, and closes the form. Returns why it failed.
    func save(_ changes: [FinanceChange], effect: FinanceEffect, notice text: (FinanceEditResult) -> String) async -> String? {
        guard !isWriting else { return Self.busy }
        isWriting = true
        defer { isWriting = false }
        guard let input = try? FinanceChange.input(changes) else { return "Sjel cannot write this change." }
        switch await client.apply(input) {
        case .failure(let error): return error.message
        case .success(let result):
            if let id = result.changeId {
                effects[id] = effect
                notice = Notice(text: text(result), undoID: id)
            }
            sheet = nil
            await refresh(effect)
            return nil
        }
    }

    /// There is no form for this change, so its error goes to the bar.
    func remove(_ bill: FinanceValues.Pending) async {
        if let error = await save([.removePending(index: bill.index, name: bill.name)], effect: .rules, notice: { _ in "Removed “\(bill.name)” from the pending bills." }) {
            notice = Notice(text: error, isError: true)
        }
    }

    /// Saves the change of a proposal. Undo brings the files and the proposal back.
    func accept(_ proposal: FinanceProposals.Proposal) async {
        await decide(proposal, "Accepted: \(proposal.title)", effect: .everything) { await $0.accept(proposal.id, proposal.seen).map(\.changeId) }
    }

    func reject(_ proposal: FinanceProposals.Proposal) async {
        await decide(proposal, "Rejected: \(proposal.title)", effect: nil) { await $0.reject(proposal.id).map(\.changeId) }
    }

    /// `effect` is nil when no figure can move.
    private func decide(_ proposal: FinanceProposals.Proposal, _ text: String, effect: FinanceEffect?, _ run: (Client) async -> Client.Answer<String?>) async {
        guard !isWriting else { return }
        isWriting = true
        defer { isWriting = false }
        switch await run(client) {
        case .failure(let error): notice = Notice(text: error.message, isError: true)
        case .success(let id):
            if let id { effects[id] = effect ?? .everything }
            notice = Notice(text: text, undoID: id)
        }
        // Also after a refusal, because the card can be out of date.
        proposals.markOutdated()
        await proposals.refresh()
        if notice?.isError == false, let effect { await refresh(effect) }
    }

    func undo(_ id: String) async {
        guard !isWriting else { return }
        isWriting = true
        defer { isWriting = false }
        switch await client.undo(id) {
        case .failure(let error): notice = Notice(text: "Not undone. \(error.message)", isError: true)
        case .success(let undone):
            notice = Notice(text: "Undone: \(undone.label)")
            intake = nil
            if history.value != nil {
                history.markOutdated()
                await history.refresh()
            }
            await refresh(effects[id] ?? .everything)
        }
    }

    func dismissNotice() { notice = nil }

    // MARK: - Files

    /// Imports every file that passes its checks. Files dropped on an open result join it, so a statement finds its export.
    func add(_ urls: [URL]) async {
        let paths = urls.filter(\.isFileURL).map(\.path)
        guard !isWriting, !paths.isEmpty else { return }
        var next = sheet == .inbox ? intake ?? FinanceIntake() : FinanceIntake()
        next.add(paths)
        intake = next
        sheet = .inbox
        await runIntake()
    }

    /// Runs again with all files and all answers so far.
    func answer(_ path: String, with answer: FinanceIntake.Answer) async {
        guard !isWriting, intake != nil else { return }
        intake?.answer(path, with: answer)
        await runIntake()
    }

    func retryIntake() async {
        guard !isWriting, intake != nil else { return }
        await runIntake()
    }

    private func runIntake() async {
        guard let input = try? intake?.input() else { return }
        isWriting = true
        defer { isWriting = false }
        switch await client.inbox(input) {
        case .failure(let error): intake?.error = error
        case .success(let report):
            let done = intake?.merge(report) ?? []
            guard let id = report.changeId else { return }
            effects[id] = .everything
            notice = Notice(text: FinanceIntake.summary(done), undoID: id)
            await refresh(.everything)
        }
    }

    // MARK: - Refresh

    /// Waits for the lists that the controls use, so no control acts on an old row. The other cards follow.
    private func refresh(_ effect: FinanceEffect) async {
        let before = refreshing
        refreshing = Task { [refreshStore] in
            await before?.value
            await refreshStore?(effect)
        }
        func reload<Value>(_ feed: FinanceFeed<Value>) async {
            // A list that never opened loads when it does.
            guard feed.loadedAt != nil || feed.isLoading else { return }
            feed.markOutdated()
            await feed.refresh()
        }
        if effect == .payments || effect == .everything {
            async let all: Void = reload(allPayments)
            await reload(openPayments)
            await all
        }
        if effect != .payments { await reload(values) }
        // A proposal fits only the files that its agent read.
        await reload(proposals)
    }

    private static let busy = "Sjel still saves another change."
}
