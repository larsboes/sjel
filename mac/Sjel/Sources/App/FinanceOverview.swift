import AppKit
import Foundation
import Observation
import SjelKit
import SwiftUI

/// The keys of `finance overview --json` that the Today card and the Finance page read. Amounts stay strings, as the CLI writes them.
/// An empty ledger prints only `as_of` and `freshness`, so the other keys are optional.
struct FinanceOverview: Decodable, Equatable, Sendable {
    struct Account: Decodable, Equatable, Sendable {
        let account: String
        let daysSince: Int
        let stale: Bool
    }

    struct Action: Decodable, Equatable, Sendable {
        let kind: String
        let title: String
        let command: String
    }

    struct LastMonth: Decodable, Equatable, Sendable {
        let month: String
        let spending: String
        let changePct: String?
        let statementChecked: Bool
    }

    struct Charge: Decodable, Equatable, Sendable {
        let nextDate: String
        let description: String
        let lastEur: String
    }

    struct Month: Decodable, Equatable, Sendable {
        let month: String
        let rows: Int
        let income: String
        let spending: String
        let net: String
        let statementChecked: Bool
    }

    struct Category: Decodable, Equatable, Sendable {
        let category: String
        let total: String
        let monthlyAvg: String
        /// Nil when the window before had no spending in this category.
        let changePct: String?
    }

    struct Uncategorized: Decodable, Equatable, Sendable {
        let count: Int
        let total: String
    }

    private struct CashFlow: Decodable { let months: [Month] }

    let freshness: [Account]
    let nextActions: [Action]
    let uncategorized: Uncategorized?
    let lastMonth: LastMonth?
    let upcoming: [Charge]
    /// Complete calendar months, oldest first.
    let months: [Month]
    /// Largest total first.
    let categories: [Category]

    private enum CodingKeys: String, CodingKey {
        case freshness, nextActions, uncategorized, lastMonth, upcoming, cashFlow, categories
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        freshness = try c.decode([Account].self, forKey: .freshness)
        nextActions = try c.decodeIfPresent([Action].self, forKey: .nextActions) ?? []
        uncategorized = try c.decodeIfPresent(Uncategorized.self, forKey: .uncategorized)
        lastMonth = try c.decodeIfPresent(LastMonth.self, forKey: .lastMonth)
        upcoming = try c.decodeIfPresent([Charge].self, forKey: .upcoming) ?? []
        months = try c.decodeIfPresent(CashFlow.self, forKey: .cashFlow)?.months ?? []
        categories = try c.decodeIfPresent([Category].self, forKey: .categories) ?? []
    }

    static func decode(_ data: Data) throws -> FinanceOverview {
        try FinanceCLI.decoder.decode(FinanceOverview.self, from: data)
    }

    var uncategorizedRows: Int { uncategorized?.count ?? 0 }
    var isEmpty: Bool { freshness.isEmpty }
    var staleAccounts: [Account] { freshness.filter(\.stale) }
    var oldestStale: Account? { staleAccounts.max { $0.daysSince < $1.daysSince } }
    var nextAction: Action? { nextActions.first }
    /// The `ledger-import` line for the first stale account. Run it from the repo root.
    var importCommand: String? { nextActions.first { $0.kind == "import" }?.command }
    var nextCharge: Charge? { upcoming.first }

    /// Last month's spending against the month before. Nil when there is nothing to compare.
    var spendingTrend: FinanceTrend? { FinanceTrend(changePct: lastMonth?.changePct) }
}

/// A change of spending in percent, without its sign.
enum FinanceTrend: Equatable {
    case up(String), down(String), flat

    init?(changePct: String?) {
        guard let changePct, let value = Decimal(string: changePct) else { return nil }
        if value > 0 { self = .up(changePct) } else if value < 0 { self = .down(String(changePct.dropFirst())) } else { self = .flat }
    }
}

/// Why a finance command gave no result. The message is for the window only. Sjel never logs it.
enum FinanceCLIError: Error, Equatable {
    case toolMissing
    case failed(String)
    case invalidOutput(command: String)

    var message: String {
        switch self {
        case .toolMissing: "uv is not installed (brew install uv)."
        case .failed(let line): line
        case .invalidOutput(let command): "finance \(command) printed no valid JSON."
        }
    }
}

/// Runs a command of `finance/finance.py` and reads its JSON. The figures never leave the process.
enum FinanceCLI {
    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    /// Runs off the main actor. `arguments` starts with the command name. `input` reaches the command as a private file,
    /// because every process on the Mac can read arguments.
    static func load<Value: Sendable>(_ arguments: [String], input: Data? = nil, decode: @escaping @Sendable (Data) throws -> Value) async -> Result<Value, FinanceCLIError> {
        await Task.detached(priority: .utility) {
            guard let uv = SjelPaths.uv else { return .failure(.toolMissing) }
            let finance = SjelPaths.repoRoot.appending(path: "finance").path
            do {
                let output = try withInputFile(input) { file in
                    try Subprocess.run(uv, arguments: ["run", "--directory", finance, "python", "finance.py"] + arguments + (file.map { ["--input", $0.path] } ?? []))
                }
                return interpret(output, command: arguments.first ?? "", decode: decode)
            } catch {
                return .failure(.failed(error.localizedDescription))
            }
        }.value
    }

    /// Writes `input` to a file that only this user can read, and removes it when `body` ends.
    static func withInputFile<Result>(_ input: Data?, _ body: (URL?) throws -> Result) throws -> Result {
        guard let input else { return try body(nil) }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "sjel-finance-\(UUID())")
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let file = folder.appending(path: "input.json")
        guard files.createFile(atPath: file.path, contents: input, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return try body(file)
    }

    /// The last stderr line names the error without the traceback.
    static func interpret<Value>(_ output: Subprocess.Output, command: String, decode: (Data) throws -> Value) -> Result<Value, FinanceCLIError> {
        guard output.exitCode == 0 else {
            let line = output.stderrText.split(separator: "\n").last.map { String($0.trimmingPrefix("error: ")) }
            return .failure(.failed(line.map { String($0.prefix(160)) } ?? "finance \(command) exited with \(output.exitCode)."))
        }
        guard let value = try? decode(output.stdout) else { return .failure(.invalidOutput(command: command)) }
        return .success(value)
    }
}

/// The result of one finance command. It keeps the last good value while a refresh fails.
@MainActor @Observable
final class FinanceFeed<Value: Sendable> {
    typealias Load = @Sendable () async -> Result<Value, FinanceCLIError>

    private(set) var value: Value?
    private(set) var error: FinanceCLIError?
    private(set) var isLoading = false
    private(set) var loadedAt: Date?

    @ObservationIgnored private var isOutdated = false
    private let load: Load

    init(load: @escaping Load) { self.load = load }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        repeat {
            isOutdated = false
            let result = await load()
            // The data changed while the command ran, so its answer can be old.
            guard !isOutdated else { continue }
            switch result {
            case .success(let value):
                self.value = value
                error = nil
            case .failure(let failure):
                error = failure
            }
        } while isOutdated
        loadedAt = .now
    }

    /// Call it after a change, before `refresh()`. A run that already started then runs again.
    func markOutdated() {
        isOutdated = isLoading
        loadedAt = nil
    }

    func isOlder(than maxAge: TimeInterval) -> Bool {
        loadedAt.map { Date.now.timeIntervalSince($0) >= maxAge } ?? true
    }

    func refresh(ifOlderThan maxAge: TimeInterval) async {
        if isOlder(than: maxAge) { await refresh() }
    }
}

extension FinanceFeed {
    /// For a store that does not need this feed, as in a test. It never starts a process.
    static var unavailable: FinanceFeed { FinanceFeed { .failure(.failed("Not available.")) } }
}

/// `finance overview --json`, shared by Today and the Finance page.
typealias FinanceOverviewStore = FinanceFeed<FinanceOverview>

@MainActor private let sharedFinanceOverview = FinanceOverviewStore {
    await FinanceCLI.load(["overview", "--json"], decode: FinanceOverview.decode)
}

extension FinanceFeed where Value == FinanceOverview {
    static var shared: FinanceOverviewStore { sharedFinanceOverview }
    /// Today's refresh skips a run younger than this. Retry always runs.
    static var todayMaxAge: TimeInterval { 60 }

    var overview: FinanceOverview? { value }

    func refreshIfOld() async {
        await refresh(ifOlderThan: Self.todayMaxAge)
    }

    /// `finance/pyproject.toml` has no build system, so uv installs no `finance` script. Run the module file.
    nonisolated static var terminalCommand: [String] { ["uv", "run", "--directory", "finance", "python", "finance.py", "overview"] }
}

/// How the Finance card and page write the CLI's strings. An unreadable string shows as it is.
enum FinanceFormat {
    static func euros(_ amount: String, signed: Bool = false) -> String {
        guard let value = Decimal(string: amount) else { return "\(amount) EUR" }
        let style = Decimal.FormatStyle.Currency(code: "EUR")
        return value.formatted(signed ? style.sign(strategy: .always(showZero: false)) : style)
    }

    static func month(_ key: String, _ style: Date.FormatStyle = .dateTime.month(.wide)) -> String { day("\(key)-01", style) }

    static func day(_ key: String, _ style: Date.FormatStyle = .dateTime.month(.abbreviated).day()) -> String {
        guard let date = try? Date("\(key)T12:00:00Z", strategy: .iso8601) else { return key }
        return date.formatted(style)
    }
}

/// More or less spending than before, as an arrow and a percentage.
struct FinanceTrendLabel: View {
    let trend: FinanceTrend
    let comparison: String

    var body: some View {
        switch trend {
        case .up(let pct):
            Text("\(Text("▲").foregroundStyle(.orange)) \(pct)%")
                .help("More than \(comparison)").accessibilityLabel("\(pct) percent more than \(comparison)")
        case .down(let pct):
            Text("\(Text("▼").foregroundStyle(.green)) \(pct)%")
                .help("Less than \(comparison)").accessibilityLabel("\(pct) percent less than \(comparison)")
        case .flat:
            Text("= 0.0%").foregroundStyle(SjelText.secondary).accessibilityLabel("Same as \(comparison)")
        }
    }
}

/// Today's Finance card: stale accounts first, then the next action, the to-do count, last month and the next charge.
struct FinanceCard: View {
    let store: FinanceOverviewStore
    let open: () -> Void
    /// True when Today has nothing more urgent than the import (`TodayPrimaryAction`).
    var isPrimary = false
    @State private var copied = false

    var body: some View {
        TodayPanel("Finance", systemImage: "eurosign.circle", open: open) { actions } content: { content }
            .contextMenu {
                if store.overview?.importCommand != nil { Button("Copy Import Command", action: copyImport) }
            }
            .accessibilityIdentifier("sjel.today.finance")
    }

    @ViewBuilder private var content: some View {
        if let overview = store.overview {
            VStack(alignment: .leading, spacing: 8) {
                if overview.isEmpty {
                    Text("No transactions in the ledger yet.").foregroundStyle(SjelText.secondary)
                } else {
                    summary(overview)
                }
                if let error = store.error {
                    Text("Last refresh failed: \(error.message)")
                        .font(.callout).foregroundStyle(SjelText.secondary).lineLimit(2)
                }
            }
        } else if let error = store.error {
            Label(error.message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(SjelText.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading the ledger…").foregroundStyle(SjelText.secondary)
            }
        }
    }

    @ViewBuilder private func summary(_ overview: FinanceOverview) -> some View {
        if let oldest = overview.oldestStale {
            TodayRow("\(sjelCount(overview.staleAccounts.count, "account")) stale", detail: "oldest \(oldest.daysSince) days",
                     systemImage: "exclamationmark.triangle.fill", tint: .orange)
        } else {
            TodayRow("All \(sjelCount(overview.freshness.count, "account")) fresh", systemImage: "checkmark.circle.fill", tint: .green)
        }
        // The import has its own button. Other next steps need the line.
        if overview.importCommand == nil, let action = overview.nextAction { TodayRow("Next: \(action.title)") }
        if let month = overview.lastMonth {
            line(FinanceFormat.month(month.month)) {
                if let trend = overview.spendingTrend { FinanceTrendLabel(trend: trend, comparison: "the month before") }
                Text(FinanceFormat.euros(month.spending)).monospacedDigit()
                    .help(month.statementChecked ? "Checked against a statement" : "Not checked against a statement")
            }
        }
        if overview.uncategorizedRows > 0 { line("Uncategorized") { Text(sjelCount(overview.uncategorizedRows, "row")) } }
        if let charge = overview.nextCharge {
            line("Next charge") {
                Text("\(charge.description) · \(FinanceFormat.euros(charge.lastEur)) · \(FinanceFormat.day(charge.nextDate))").lineLimit(1)
            }
        }
    }

    private func line(_ label: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(SjelText.secondary)
            Spacer(minLength: SjelSpacing.s)
            value()
        }
        .accessibilityElement(children: .combine)
    }

    private func copyImport() {
        guard let command = store.overview?.importCommand else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(2)); copied = false }
    }

    @ViewBuilder private var actions: some View {
        if store.overview?.importCommand != nil, isPrimary || copied {
            Button(copied ? "Copied" : "Copy import", action: copyImport)
                .buttonStyle(ActionButtonStyle(isPrimary: isPrimary))
                .help("Run it from ~/Developer/sjel. Replace <export.csv> with the bank export.")
        }
        if store.error != nil {
            Button("Retry") { Task { await store.refresh() } }.buttonStyle(.sjelLink).disabled(store.isLoading)
        }
    }
}
