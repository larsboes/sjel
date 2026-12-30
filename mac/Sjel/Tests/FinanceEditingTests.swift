import AppKit
import Foundation
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// Invented figures only. No ledger, no uv run.
@MainActor struct FinanceEditingTests {
    // MARK: - Numbers

    @Test(arguments: [
        ("1234.56", "1234.56"), ("1.234,56", "1234.56"), ("1,234.56", "1234.56"), ("1234,5", "1234.5"), ("1234", "1234"), ("12,5", "12.5"),
        ("1.234.567", "1234567"), ("1,234,567.8", "1234567.8"), ("12.345.678,90", "12345678.90"), ("1 234,56", "1234.56"), ("1\u{202F}234\u{00A0}567,5", "1234567.5"),
        ("€ 15", "15"), ("15,00 €", "15.00"), ("20 EUR", "20"), ("15 %", "15"), (" 7 ", "7"), ("007", "7"), ("0", "0"), ("0,00", "0.00"), ("+5", "5"),
        ("1234.560", "1234.56"), ("0.120", "0.12"), ("999999999999,99", "999999999999.99"),
    ]) static func readsGermanAndEnglishNumbers(typed: String, expected: String) {
        #expect(FinanceAmountInput.parse(typed) == .success(expected))
    }

    @Test(arguments: ["", " ", "€", "abc", "12a", "1.234", "12,345", "1.23.4", "12.34,56", "1,2,3", "1.234,5,6", "1,234.567,8", "1234.", ",5", "1.2345,6",
                      "12 34", "1 234.567,8", "1.234,567", "0.123", "1234.567", "1e5", "٣", "--5", "5-", "-5", "1000000000000", "1..2", "NaN"])
    static func refusesWhatIsUnclear(typed: String) {
        guard case .failure(let failure) = FinanceAmountInput.parse(typed) else { Issue.record("\(typed) was accepted"); return }
        #expect(!failure.message.isEmpty)
    }

    @Test static func saysWhatToWriteInstead() {
        #expect(FinanceAmountInput.parse("1.234") == .failure(.init(message: "“1.234” has two readings. Write 1234 for thousands.")))
        #expect(FinanceAmountInput.parse("1,234", places: 8) == .failure(.init(message: "“1,234” has two readings. Write 1234 for thousands, or 1,2340 for a fraction.")))
        #expect(FinanceAmountInput.parse("1,2340", places: 8) == .success("1.2340"))
        #expect(FinanceAmountInput.parse("0,125", places: 4) == .success("0.125") && FinanceAmountInput.parse("1234,567", places: 4) == .success("1234.567"))
        #expect(FinanceAmountInput.parse("-5,5", signed: true) == .success("-5.5") && FinanceAmountInput.parse("−1.000,00", signed: true) == .success("-1000.00"))
        #expect(FinanceAmountInput.parse("-0,00", signed: true) == .success("0.00"), "zero has no sign")
        #expect(FinanceAmountInput.negated("12.30") == "-12.30" && FinanceAmountInput.negated("-12.30") == "12.30" && FinanceAmountInput.negated("0.00") == "0.00")
    }

    // MARK: - Decoding and input

    @Test static func decodesTheLists() throws {
        let open = try FinanceFixtures.payments, values = try FinanceFixtures.values, history = try FinanceFixtures.history
        #expect(open.payments.count == 24 && open.payments[0].merchant == nil && open.payments[0].sharedMerchant == nil)
        #expect(open.payments[1].sharedMerchant == "rewe markt" && open.payments[1].sameMerchant.totalEur == "-312.40")
        let total = open.payments.reduce(Decimal(0)) { $0 - Decimal(string: $1.amountEur)! }
        #expect(open.unsortedSpending == "\(total)")
        #expect(try FinanceFixtures.allPayments.payments.filter { $0.matches("salary") }.map(\.id) == ["s2"])
        #expect(try FinanceFixtures.allPayments.payments.prefix(2).map(\.accountTitle) == ["Amex Platinum", "Nordbank"])
        #expect(values.rules?.limitPct == "15" && values.pending.map(\.index) == [0, 1] && values.steps[2].quantity == nil && values.accounts[1].valueEur == "-684.20")
        #expect(try FinanceValues.decode(Data(#"{"rules": null, "pending": [], "steps": [], "accounts": []}"#.utf8)).rules == nil)
        #expect(history.changes.map(\.canUndo) == [false, true, false] && history.changes[0].undone)
        let file = try FinanceFixtures.inbox([FinanceFixtures.inboxFile("a.csv", "needs", questions: ["matches"], matches: #"[{"date": "2026-11-02", "amount_eur": "-9.99", "incoming": "A", "existing": "B"}]"#)]).files[0]
        #expect(file.state == .needs && file.questions == [.matches] && file.matches[0].existing == "B" && file.period?.to == "2026-11-19")
    }

    @Test static func aStepIsEditableOnlyWhenBothListsAgree() throws {
        let values = try FinanceFixtures.values, positions = try FinanceFixtures.guide.positions
        #expect(values.step(1, of: positions[0]) == values.steps[1] && values.step(0, of: positions[1])?.position == 1)
        #expect(values.step(5, of: positions[0]) == nil)
        let moved = FinanceValues(rules: nil, pending: [], steps: [values.steps[1]].map { .init(position: 0, step: 0, name: $0.name, when: $0.when, priceEur: $0.priceEur, quantity: nil, state: .proposed) }, accounts: [])
        #expect(moved.step(0, of: positions[0]) == nil, "another price means another step")
    }

    private static func object(_ data: Data) throws -> NSDictionary { try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary) }

    @Test static func writesTheOperationsOfTheContract() throws {
        let step = try FinanceFixtures.values.steps[1]
        let data = try FinanceChange.input([
            .category(id: "p1", category: "expenses:food:groceries", scope: .merchant), .rules(reserveEur: "9000"), .addPending(name: "Tickets", amountEur: "120.00"),
            .removePending(index: 0, name: "Shoes"), .step(step, priceEur: "111.5", state: .decided), .accountValue(id: "loan", valueEur: "-4500.00", asOf: "2026-04-30"),
        ])
        let expected = try object(Data(#"""
        {"changes": [
          {"op": "category", "id": "p1", "category": "expenses:food:groceries", "scope": "merchant"}, {"op": "rules", "reserve_eur": "9000"}, {"op": "pending_add", "name": "Tickets", "amount_eur": "120.00"},
          {"op": "pending_remove", "index": 0, "name": "Shoes"},
          {"op": "step", "position": 0, "step": 1, "name": "Gamma Tools", "when": "above", "price_eur": "111.5", "state": "decided"},
          {"op": "account_value", "id": "loan", "value_eur": "-4500.00", "as_of": "2026-04-30"}]}
        """#.utf8))
        #expect(try object(data) == expected)
    }

    @Test static func theInputFileIsPrivateAndGoesAway() throws {
        struct Stop: Error {}
        var seen: URL?
        #expect(throws: Stop.self) {
            try FinanceCLI.withInputFile(Data("{}".utf8)) { file in
                let file = try #require(file)
                seen = file
                #expect(try Data(contentsOf: file) == Data("{}".utf8))
                #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
                #expect(try FileManager.default.attributesOfItem(atPath: file.deletingLastPathComponent().path)[.posixPermissions] as? Int == 0o700)
                throw Stop()
            }
        }
        #expect(!FileManager.default.fileExists(atPath: try #require(seen).deletingLastPathComponent().path))
        #expect(try FinanceCLI.withInputFile(nil) { $0 } == nil)
        let failed = Subprocess.Output(exitCode: 2, stdout: Data(), stderr: Data("error: scope must be one or merchant.\n".utf8))
        #expect(FinanceCLI.interpret(failed, command: "edit", decode: FinanceEditResult.decode) == .failure(.failed("scope must be one or merchant.")))
    }

    @Test static func readsAndWritesCategories() {
        #expect(FinanceCategory.title("expenses:food:dining-out") == "Food: Dining out" && FinanceCategory.title("income:salary") == "Income: Salary")
        #expect(FinanceCategory.account("assets:bank:ing") == "ING" && FinanceCategory.account("liabilities:card:amex-platinum") == "Amex platinum")
        #expect(FinanceCategory.path(typed: "Food: Dining out", isIncoming: false) == "expenses:food:dining-out")
        #expect(FinanceCategory.path(typed: "Bücher", isIncoming: false) == "expenses:bücher" && FinanceCategory.path(typed: "bonus", isIncoming: true) == "income:bonus")
        #expect(FinanceCategory.path(typed: "expenses:food:groceries", isIncoming: true) == "expenses:food:groceries")
        for bad in ["", "expenses", "food:", "a::b", "food & drink", "-food", "a--b"] { #expect(FinanceCategory.path(typed: bad, isIncoming: false) == nil, "\(bad)") }

        let known = ["expenses:food:groceries", "expenses:housing", "expenses:uncategorized", "income:salary"]
        func paths(_ search: String, _ isIncoming: Bool = false) -> [String] { FinanceCategoryForm.options(known, search: search, isIncoming: isIncoming).map(\.path) }
        #expect(paths("") == ["expenses:food:groceries", "expenses:housing", "income:salary"] && paths("", true).first == "income:salary")
        #expect(paths("Food: Groceries") == ["expenses:food:groceries"], "an existing name is not offered as new")
        #expect(paths("groc") == ["expenses:food:groceries", "expenses:groc"] && paths("uncategorized").isEmpty)
    }

    // MARK: - Saving

    @Test static func aSortedPaymentLeavesTheListAndTheFlowsReload() async throws {
        let open = try FinanceFixtures.payments
        let fewer = FinancePayments(categories: open.categories, payments: Array(open.payments.dropFirst()))
        let script = FinanceEditScript(apply: [.success(.init(changeId: "c9", changedRows: 1, addedRules: 0))], payments: [.success(open), .success(fewer)])
        let editor = try FinanceFixtures.editor(script), store = try FinanceFixtures.store(script, editor: editor)
        await editor.load(for: .spending)
        editor.sheet = .payment(open.payments[0])
        let error = await editor.save([.category(id: "p0", category: "expenses:housing", scope: .one)], effect: .payments) { "Sorted \($0.changedRows)" }
        #expect(error == nil && editor.sheet == nil && !editor.isWriting)
        #expect(editor.openPayments.value?.payments.first?.id == "p1")
        #expect(editor.notice == .init(text: "Sorted 1", undoID: "c9"))
        await editor.refreshing?.value
        #expect(await script.loads == ["payments": 2, "overview": 1, "flows": 1, "plan": 1, "tax": 1], "only what a category can change")
        #expect(store.flows.value != nil)
    }

    @Test static func aFailedSaveKeepsTheFormAndLoadsNothing() async throws {
        let script = FinanceEditScript(apply: [.failure(.failed("limit_pct must not exceed 100."))])
        let editor = try FinanceFixtures.editor(script), store = try FinanceFixtures.store(script, editor: editor)
        editor.sheet = .bill
        let error = await editor.save([.rules(limitPct: "120")], effect: .rules) { _ in "" }
        #expect(error == "limit_pct must not exceed 100." && editor.sheet == .bill && editor.notice == nil && !editor.isWriting)
        #expect(await script.loads.isEmpty && store.guide.value == nil)
    }

    @Test static func aRemovedBillReportsItsErrorInTheBar() async throws {
        let script = FinanceEditScript(apply: [.failure(.failed("The list of pending charges changed. Reload it and try again."))])
        let editor = try FinanceFixtures.editor(script)
        await editor.remove(try FinanceFixtures.values.pending[1])
        #expect(editor.notice?.isError == true && editor.notice?.undoID == nil)
        #expect(try object(await script.applied[0]) == object(Data(#"{"changes": [{"op": "pending_remove", "index": 1, "name": "Shoes"}]}"#.utf8)))
    }

    @Test static func anUnchangedFileShowsNoUndo() async throws {
        let script = FinanceEditScript(apply: [.success(.init(changeId: nil, changedRows: 0, addedRules: 0))])
        let editor = try FinanceFixtures.editor(script)
        #expect(await editor.save([.rules(limitPct: "15")], effect: .rules) { _ in "x" } == nil)
        #expect(editor.notice == nil)
    }

    @Test static func undoReloadsWhatTheChangeTouched() async throws {
        let script = FinanceEditScript(apply: [.success(.init(changeId: "c9", changedRows: 0, addedRules: 0))],
                                       undo: [.success(.init(id: "c9", label: "Change the rules")), .failure(.failed("guide.toml changed since then. Nothing was undone."))])
        let editor = try FinanceFixtures.editor(script), store = try FinanceFixtures.store(script, editor: editor)
        await editor.load(for: .plan)
        _ = await editor.save([.rules(limitPct: "20")], effect: .rules) { _ in "Investment rules changed." }
        await editor.undo("c9")
        #expect(editor.notice == .init(text: "Undone: Change the rules"))
        await editor.refreshing?.value
        #expect(await script.loads == ["values": 3, "guide": 2])
        await editor.undo("c8")
        #expect(editor.notice?.isError == true && editor.notice?.text.hasSuffix("Nothing was undone.") == true)
        #expect(await script.undone == ["c9", "c8"] && store.guide.value != nil)
    }

    @Test static func onlyOneWriteRunsAtATime() async throws {
        let gate = Gate()
        let editor = FinanceEditor(client: .init(payments: { _ in .failure(.toolMissing) }, values: { .failure(.toolMissing) }, history: { .failure(.toolMissing) },
                                                 apply: { _ in await gate.wait(); return .success(.init(changeId: nil, changedRows: 0, addedRules: 0)) },
                                                 inbox: { _ in .failure(.toolMissing) }, undo: { _ in .failure(.toolMissing) },
                                                 proposals: { .failure(.toolMissing) }, accept: { _, _ in .failure(.toolMissing) }, reject: { _ in .failure(.toolMissing) }))
        let first = Task { await editor.save([.rules(limitPct: "1")], effect: .rules) { _ in "" } }
        while !editor.isWriting { await Task.yield() }
        #expect(await editor.save([.rules(limitPct: "2")], effect: .rules) { _ in "" } != nil)
        await editor.add([URL(filePath: "/sample/a.csv")])
        #expect(editor.intake == nil && editor.sheet == nil)
        await gate.open()
        #expect(await first.value == nil && !editor.isWriting)
    }

    @Test static func aFeedRunsAgainWhenTheDataChangedMeanwhile() async throws {
        let gate = Gate(), counter = Counter()
        let feed = FinanceFeed<Int> { let run = await counter.next(); if run == 1 { await gate.wait() }; return .success(run) }
        let first = Task { await feed.refresh() }
        while await counter.count == 0 { await Task.yield() }
        feed.markOutdated()
        await gate.open()
        await first.value
        #expect(feed.value == 2 && !feed.isLoading)
    }

    private actor Gate {
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
        func open() { isOpen = true; waiting.forEach { $0.resume() }; waiting = [] }
    }

    private actor Counter {
        private(set) var count = 0
        func next() -> Int { count += 1; return count }
    }

    // MARK: - Files

    @Test static func anAnswerSendsAllFilesAndKeepsTheFirstOutcome() async throws {
        let file = FinanceFixtures.inboxFile
        let script = FinanceEditScript(inbox: [
            .success(try FinanceFixtures.inbox([file("ing.csv", "imported", "ING", "assets:bank:ing", "12 new bookings.", 12, 3, [], "[]"),
                                                file("amex.csv", "needs", "Amex", nil, "", 8, 0, ["account", "balances"], "[]")], change: "c1")),
            .success(try FinanceFixtures.inbox([file("ing.csv", "known", "ING", "assets:bank:ing", "", 0, 0, [], "[]"),
                                                file("amex.csv", "failed", "Amex", "liabilities:card:amex", "The difference is 10.00 EUR.", 8, 0, [], "[]")])),
            .success(try FinanceFixtures.inbox([file("ing.csv", "known", "ING", "assets:bank:ing", "", 0, 0, [], "[]"),
                                                file("amex.csv", "imported", "Amex", "liabilities:card:amex", "8 new bookings.", 8, 2, [], "[]")], change: "c2")),
        ])
        let editor = try FinanceFixtures.editor(script), store = try FinanceFixtures.store(script, editor: editor)
        await editor.add([URL(filePath: "/sample/ing.csv"), URL(filePath: "/sample/amex.csv"), URL(string: "https://example.com/a.csv")!])
        #expect(editor.sheet == .inbox && editor.intake?.isWaiting == true)
        #expect(editor.notice?.undoID == "c1" && editor.notice?.text.contains("12") == true && editor.notice?.text.contains("1 file") == true)

        await editor.answer("/sample/amex.csv", with: .init(account: "liabilities:card:amex", openingEur: "-100.00", closingEur: "-55.00"))
        let failed = try #require(editor.intake?.files[1])
        #expect(failed.state == .failed && editor.intake?.fields(for: failed) == [.account, .balances], "a wrong balance can be corrected")
        #expect(editor.intake?.files[0].state == .imported, "a file that is done keeps its outcome")
        #expect(editor.notice?.undoID == "c1", "a run without a change keeps the bar")

        await editor.answer("/sample/amex.csv", with: .init(openingEur: "-110.00"))
        #expect(try object(await script.intakes[2]) == object(Data(#"""
        {"files": ["/sample/ing.csv", "/sample/amex.csv"], "answers": {"/sample/amex.csv": {"account": "liabilities:card:amex", "opening_eur": "-110.00", "closing_eur": "-55.00"}}}
        """#.utf8)))
        #expect(editor.intake?.isWaiting == false && editor.intake?.unsortedCount == 5)
        #expect(editor.notice?.undoID == "c2" && editor.notice?.text.contains("8 new payments from 1 file") == true)
        await editor.refreshing?.value
        #expect(store.netWorth.value != nil && store.taxYear.value != nil)
    }

    @Test static func knownFilesShowNoUndoAndACrashCanRunAgain() async throws {
        let known = try FinanceFixtures.inbox([FinanceFixtures.inboxFile("a.csv", "known")])
        let script = FinanceEditScript(inbox: [.failure(.failed("Use a directory for the yearly ledger.")), .success(known), .success(known)])
        let editor = try FinanceFixtures.editor(script)
        await editor.add([URL(filePath: "/sample/a.csv")])
        #expect(editor.intake?.error != nil && editor.intake?.files.isEmpty == true)
        await editor.retryIntake()
        #expect(editor.intake?.error == nil && editor.intake?.files.count == 1 && editor.notice == nil)
        await editor.add([URL(filePath: "/sample/b.pdf")])
        #expect(editor.intake?.paths == ["/sample/a.csv", "/sample/b.pdf"], "a file dropped on the open result joins it")
        editor.sheet = nil
        #expect(await script.loads.isEmpty)
    }

    @Test static func turnsTheAmountOwedIntoABalance() throws {
        let day = try #require(FinanceDay.date("2026-10-20"))
        func answer(_ opening: String, _ closing: String, _ isDebt: Bool, _ fields: [FinanceInbox.Question] = [.period, .balances]) -> Result<FinanceIntake.Answer, FinanceAmountInput.Invalid> {
            FinanceAnswerForm.answer(fields: fields, account: "x", from: day, to: day, opening: opening, closing: closing, isDebt: isDebt)
        }
        #expect(answer("1.247,06", "-20", true) == .success(.init(periodStart: "2026-10-20", periodEnd: "2026-10-20", openingEur: "-1247.06", closingEur: "20")), "a minus is a credit")
        #expect(answer("100", "-20", false) == .success(.init(periodStart: "2026-10-20", periodEnd: "2026-10-20", openingEur: "100", closingEur: "-20")))
        #expect(answer("", "", true, [.account, .matches]) == .success(.init(account: "x", acceptMatches: true)))
        guard case .failure(let failure) = answer("5", "1.234", true) else { Issue.record("accepted"); return }
        #expect(failure.message.hasPrefix("At the end: "))
    }

    // MARK: - Snapshots

    /// Set `TEST_RUNNER_SJEL_SNAPSHOT_DIR` to keep the images.
    @Test static func drawsTheEditingTabs() async throws {
        let script = FinanceEditScript(apply: [.success(.init(changeId: "c9", changedRows: 7, addedRules: 1))])
        let editor = try FinanceFixtures.editor(script), store = try FinanceFixtures.store(script, editor: editor)
        await store.refresh()
        for tab in FinanceTab.allCases { await editor.load(for: tab) }
        await editor.allPayments.refresh()
        _ = await editor.save([.category(id: "p1", category: "expenses:food:groceries", scope: .merchant)], effect: .payments) { _ in "Sorted 7 payments into Food: Groceries. New imports from Rewe Markt go there too." }
        await editor.refreshing?.value
        let view = FinanceView(store: store)
        for scheme in [ColorScheme.light, .dark] {
            for width in [CGFloat(700), 1600] {
                for tab in [FinanceTab.spending, .plan, .investments, .accounts] {
                    try autoreleasepool { try draw(view.page(tab, width: width), width, scheme, "edit-\(tab.rawValue)-\(Int(width))") }
                }
                let all = SjelCard { FinanceSortSection(editor: editor, search: "sa", showsAll: true) }.environment(\.financeLayout, FinanceLayout(width: width)).padding(SjelSpacing.l)
                try draw(all, width, scheme, "edit-all-payments-\(Int(width))")
            }
            try draw(FinanceNoticeBar(notice: try #require(editor.notice), editor: editor), 700, scheme, "edit-notice")
        }
    }

    @Test static func drawsTheForms() async throws {
        let editor = try FinanceFixtures.editor(), values = try FinanceFixtures.values, open = try FinanceFixtures.payments
        await editor.history.refresh()
        let day = try #require(FinanceDay.date("2026-12-22"))
        for scheme in [ColorScheme.light, .dark] {
            try draw(FinanceCategoryForm(payment: open.payments[1], categories: open.categories, editor: editor, selection: "expenses:food:groceries"), 460, scheme, "form-category-merchant")
            try draw(FinanceCategoryForm(payment: open.payments[0], categories: open.categories, editor: editor, search: "lodging: alps", selection: "expenses:lodging:alps"), 460, scheme, "form-category-new")
            try draw(FinanceRulesForm(rules: try #require(values.rules), editor: editor), 460, scheme, "form-rules")
            try draw(FinanceStepForm(step: values.steps[1], editor: editor), 460, scheme, "form-step")
            try draw(FinanceAccountForm(account: values.accounts[1], isDebt: true, editor: editor, today: day), 460, scheme, "form-account")
            try draw(FinanceBillForm(editor: editor, name: "Train tickets", amount: "1.234"), 460, scheme, "form-bill")
            try draw(FinanceForm(title: "Edit investment rules", detail: "A failed save.", editor: editor, canSave: true, save: { nil }, error: "Limit per company: Use at most 2 decimals.") { FinanceField(label: "Limit per company", text: .constant("15,123"), unit: "%") }, 460, scheme, "form-error")
            try draw(FinanceHistorySheet(editor: editor), 520, scheme, "history")
        }
    }

    @Test static func drawsTheResults() async throws {
        let file = FinanceFixtures.inboxFile
        let match = #"[{"date": "2026-11-02", "amount_eur": "-9.99", "incoming": "EXAMPLE STREAMING BERLIN", "existing": "Example Streaming"}, {"date": "2026-11-05", "amount_eur": "-42.00", "incoming": "SAMPLE FUEL", "existing": "Sample Fuel Station"}]"#
        let runs: [(String, [String])] = [
            ("done", [file("Umsatzanzeige_DE00_20261222.csv", "imported", "ING", "assets:bank:ing", "43 new bookings. The ledger has no bookings for 2026-08-04 to 2026-08-31. A statement may be missing.", 43, 9, [], "[]"),
                      file("Kontoauszug November.pdf", "filed", "ING", nil, "ING account statement for 2026.", 0, 0, [], "[]"),
                      file("old.csv", "known", "Amex", "liabilities:card:amex", "The ledger already has every booking of this file.", 0, 0, [], "[]"),
                      file("photo.png", "unknown", nil, nil, "Sjel reads CSV and PDF files.", 0, 0, [], "[]")]),
            ("questions", [file("activity.csv", "needs", "Amex", nil, "", 21, 0, ["account", "period", "balances"], "[]")]),
            ("card", [file("activity.csv", "needs", "Amex", "liabilities:card:amex", "", 21, 0, ["balances"], "[]")]),
            ("matches", [file("activity.csv", "needs", "Amex", "liabilities:card:amex", "", 21, 0, ["matches"], match)]),
        ]
        for (name, files) in runs {
            let editor = try FinanceFixtures.editor(FinanceEditScript(inbox: [.success(try FinanceFixtures.inbox(files, change: "c1"))]))
            await editor.add([URL(filePath: "/sample/activity.csv")])
            for scheme in [ColorScheme.light, .dark] { try draw(FinanceIntakeSheet(editor: editor) {}, 620, scheme, "files-\(name)") }
        }
        let wrong = try FinanceFixtures.editor(FinanceEditScript(inbox: [
            .success(try FinanceFixtures.inbox([file("activity.csv", "needs", "Amex", "liabilities:card:amex", "", 21, 0, ["balances"], "[]")])),
            .success(try FinanceFixtures.inbox([file("activity.csv", "failed", "Amex", "liabilities:card:amex", "The balances do not match. The difference is 10.00 EUR.", 21, 0, [], "[]")])),
        ]))
        await wrong.add([URL(filePath: "/sample/activity.csv")])
        await wrong.answer("/sample/activity.csv", with: .init(openingEur: "-100", closingEur: "-55"))
        try draw(FinanceIntakeSheet(editor: wrong) {}, 620, .light, "files-failed")
    }

    private static func draw(_ view: some View, _ width: CGFloat, _ scheme: ColorScheme, _ name: String) throws {
        let label = "\(name)-\(scheme == .dark ? "dark" : "light")"
        let image = try #require(TodaySnapshotTests.render(view, width: width, scheme: scheme))
        #expect(TodaySnapshotTests.colors(in: image) > 5, "\(label) is blank")
        #expect(image.size.width == width, "\(label) is wider than its window")
        try TodaySnapshotTests.save(image, as: label)
    }
}
