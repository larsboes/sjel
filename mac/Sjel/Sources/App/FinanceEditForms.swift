import SjelKit
import SwiftUI

/// The form or list that is open in front of the Finance page.
struct FinanceSheetView: View {
    let sheet: FinanceSheet
    let editor: FinanceEditor
    let sortPayments: () -> Void

    var body: some View {
        switch sheet {
        case .inbox: FinanceIntakeSheet(editor: editor, sortPayments: sortPayments)
        case .history: FinanceHistorySheet(editor: editor)
        case .bill: FinanceBillForm(editor: editor)
        case .payment(let payment): FinanceCategoryForm(payment: payment, categories: editor.openPayments.value?.categories ?? editor.allPayments.value?.categories ?? [], editor: editor)
        case .rules(let rules): FinanceRulesForm(rules: rules, editor: editor)
        case .step(let step): FinanceStepForm(step: step, editor: editor)
        case .account(let account, let isDebt): FinanceAccountForm(account: account, isDebt: isDebt, editor: editor)
        case .instrument(let holding, let classes): FinanceInstrumentForm(holding: holding, classes: classes, editor: editor)
        }
    }
}

/// A title, the fields, the reason a save failed, then Cancel and Save.
struct FinanceForm<Content: View>: View {
    let title: String
    let detail: String
    let editor: FinanceEditor
    var saveTitle = "Save"
    let canSave: Bool
    /// Returns why it failed. The editor closes the form after a success.
    let save: () async -> String?
    @State var error: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.l) {
            VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                Text(title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                FinanceNote(detail)
            }
            VStack(alignment: .leading, spacing: SjelSpacing.m) { content }.disabled(editor.isWriting)
            if let error { FinanceFormError(text: error) }
            HStack(spacing: SjelSpacing.s) {
                Spacer()
                if editor.isWriting { ProgressView().controlSize(.small).accessibilityLabel("Saving") }
                Button("Cancel", role: .cancel) { editor.sheet = nil }.keyboardShortcut(.cancelAction)
                Button(saveTitle) {
                    error = nil
                    Task { error = await save() }
                }
                .keyboardShortcut(.defaultAction).disabled(!canSave)
                .accessibilityIdentifier("sjel.finance.save")
            }
            .disabled(editor.isWriting)
        }
        .padding(SjelSpacing.xl)
        .frame(width: 460)
        .interactiveDismissDisabled(editor.isWriting)
        .onChange(of: error) { if let error { AccessibilityNotification.Announcement(error).post() } }
    }
}

struct FinanceFormError: View {
    let text: String

    var body: some View {
        Label { Text(text).textSelection(.enabled) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
    }
}

/// A label and a field with its unit. Both decimal signs work.
struct FinanceField: View {
    let label: String
    @Binding var text: String
    var unit = "€"
    var prompt = "0.00"
    var width: CGFloat = 130

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
            Text(label).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
            TextField(label, text: $text, prompt: Text(prompt)).labelsHidden()
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit().frame(width: width)
                .accessibilityLabel(unit == "%" ? "\(label), percent" : unit == "€" ? "\(label), euros" : label)
            Text(unit).foregroundStyle(SjelText.secondary).frame(width: 14, alignment: .leading).accessibilityHidden(true)
        }
    }
}

/// Reads the changed fields of a form. An untouched field stays out of the change.
struct FinanceFieldReader {
    private(set) var error: String?

    mutating func changed(_ text: String, from original: String?, _ label: String, places: Int = 2, signed: Bool = false) -> String? {
        guard text != original ?? "" else { return nil }
        return read(text, label, places: places, signed: signed)
    }

    mutating func read(_ text: String, _ label: String, places: Int = 2, signed: Bool = false) -> String? {
        switch FinanceAmountInput.parse(text, places: places, signed: signed) {
        case .success(let value): return value
        case .failure(let failure):
            if error == nil { error = "\(label): \(failure.message)" }
            return nil
        }
    }
}

struct FinanceRulesForm: View {
    let rules: FinanceValues.Rules
    let editor: FinanceEditor
    @State private var reserve: String
    @State private var keep: String
    @State private var limit: String

    init(rules: FinanceValues.Rules, editor: FinanceEditor) {
        self.rules = rules
        self.editor = editor
        _reserve = State(initialValue: rules.reserveEur ?? "")
        _keep = State(initialValue: rules.keepEur ?? "")
        _limit = State(initialValue: rules.limitPct ?? "")
    }

    var body: some View {
        FinanceForm(title: "Edit investment rules", detail: "Sjel compares your money and your companies with these numbers.", editor: editor,
                    canSave: reserve != rules.reserveEur ?? "" || keep != rules.keepEur ?? "" || limit != rules.limitPct ?? "", save: save) {
            // A rule without an account in the file cannot get an amount here.
            if rules.reserveEur != nil { FinanceField(label: "Emergency reserve", text: $reserve) }
            if rules.keepEur != nil { FinanceField(label: "Kept for card bills", text: $keep) }
            FinanceField(label: "Limit per company", text: $limit, unit: "%", prompt: "15")
        }
    }

    private func save() async -> String? {
        var reader = FinanceFieldReader()
        let change = FinanceChange.rules(limitPct: reader.changed(limit, from: rules.limitPct, "Limit per company"),
                                         reserveEur: reader.changed(reserve, from: rules.reserveEur, "Emergency reserve"),
                                         keepEur: reader.changed(keep, from: rules.keepEur, "Kept for card bills"))
        if let error = reader.error { return error }
        return await editor.save([change], effect: .rules) { _ in "Investment rules changed." }
    }
}

struct FinanceBillForm: View {
    let editor: FinanceEditor
    @State var name = ""
    @State var amount = ""

    var body: some View {
        FinanceForm(title: "Add a pending bill", detail: "For a charge that is not in your account yet. It counts as an open bill.", editor: editor,
                    canSave: !trimmed.isEmpty && !amount.isEmpty, save: save) {
            HStack(spacing: SjelSpacing.s) {
                Text("What for").frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                TextField("What for", text: $name, prompt: Text("Train tickets")).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 260)
                Color.clear.frame(width: 14, height: 1)
            }
            FinanceField(label: "Amount", text: $amount)
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save() async -> String? {
        var reader = FinanceFieldReader()
        guard let amount = reader.read(amount, "Amount") else { return reader.error }
        return await editor.save([.addPending(name: trimmed, amountEur: amount)], effect: .rules) { _ in "Added “\(trimmed)” to the pending bills." }
    }
}

struct FinanceStepForm: View {
    let step: FinanceValues.Step
    let editor: FinanceEditor
    @State private var price: String
    @State private var quantity: String
    @State private var state: FinanceGuide.Step.State

    init(step: FinanceValues.Step, editor: FinanceEditor) {
        self.step = step
        self.editor = editor
        _price = State(initialValue: step.priceEur)
        _quantity = State(initialValue: step.quantity ?? "")
        _state = State(initialValue: step.state)
    }

    var body: some View {
        FinanceForm(title: "Edit a step of \(step.name)", detail: "This changes your plan only. Sjel never places an order.", editor: editor,
                    canSave: price != step.priceEur || quantity != step.quantity ?? "" || state != step.state, save: save) {
            FinanceField(label: step.when == .above ? "Price at or above" : "Week closes below", text: $price)
            FinanceField(label: "Quantity", text: $quantity, unit: "", prompt: "None")
            HStack {
                Text("State").frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                Picker("State", selection: $state) {
                    Text("Proposal").tag(FinanceGuide.Step.State.proposed)
                    Text("Decided").tag(FinanceGuide.Step.State.decided)
                    Text("Done").tag(FinanceGuide.Step.State.done)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
    }

    private func save() async -> String? {
        var reader = FinanceFieldReader()
        let change = FinanceChange.step(step, priceEur: reader.changed(price, from: step.priceEur, "Price", places: 4),
                                        quantity: reader.changed(quantity, from: step.quantity, "Quantity", places: 8),
                                        state: state == step.state ? nil : state)
        if let error = reader.error { return error }
        return await editor.save([change], effect: .rules) { _ in "Changed a step of \(step.name)." }
    }
}

struct FinanceAccountForm: View {
    let account: FinanceValues.Account
    let isDebt: Bool
    let editor: FinanceEditor
    @State private var value: String
    @State private var day: Date

    init(account: FinanceValues.Account, isDebt: Bool, editor: FinanceEditor, today: Date = .now) {
        self.account = account
        self.isDebt = isDebt
        self.editor = editor
        _value = State(initialValue: isDebt ? FinanceAmountInput.negated(account.valueEur) : account.valueEur)
        _day = State(initialValue: today)
    }

    var body: some View {
        FinanceForm(title: account.name, detail: "Now: \(euros(account.valueEur)), entered for \(fullDay(account.asOf)).", editor: editor,
                    canSave: !value.isEmpty, save: save) {
            FinanceField(label: isDebt ? "Amount you owe" : "Value", text: $value)
            HStack {
                Text("On this date").frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
                DatePicker("On this date", selection: $day, in: ...max(day, .now), displayedComponents: .date).labelsHidden()
            }
        }
    }

    private func save() async -> String? {
        var reader = FinanceFieldReader()
        guard let typed = reader.read(value, isDebt ? "Amount you owe" : "Value") else { return reader.error }
        let change = FinanceChange.accountValue(id: account.id, valueEur: isDebt ? FinanceAmountInput.negated(typed) : typed, asOf: FinanceDay.text(day))
        return await editor.save([change], effect: .accounts) { _ in "Changed the value of \(account.name)." }
    }
}

/// A small button beside a value that the owner can edit.
struct FinanceEditButton: View {
    let label: String
    let editor: FinanceEditor
    let sheet: FinanceSheet?

    var body: some View {
        Button(label, systemImage: "pencil") { editor.sheet = sheet }
            .labelStyle(.iconOnly).buttonStyle(.sjelLink).help(label)
            .disabled(editor.isWriting || sheet == nil)
            // A row without an edit keeps the column.
            .opacity(sheet == nil ? 0 : 1).accessibilityHidden(sheet == nil)
    }
}

/// The pending bills and the button for the rules, below the rules on Plan.
struct FinanceRuleControls: View {
    let editor: FinanceEditor

    var body: some View {
        if let error = editor.values.error {
            FinanceErrorLine(error: error, hasValue: editor.values.value != nil, title: "Editing", isLoading: editor.values.isLoading, retry: editor.values.refresh)
        }
        if let values = editor.values.value, let rules = values.rules {
            Button("Edit Rules…") { editor.sheet = .rules(rules) }.disabled(editor.isWriting)
                .accessibilityIdentifier("sjel.finance.editRules")
            Divider()
            FinanceHeading("Pending bills")
            if values.pending.isEmpty { FinanceNote("None. Add a charge that is not in your account yet.") }
            ForEach(values.pending) { bill in
                HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                    FinanceColumns(title: bill.name, cells: [euros(bill.amountEur)], widths: [110]).accessibilityElement(children: .combine)
                    Button("Remove \(bill.name)", systemImage: "minus.circle") { Task { await editor.remove(bill) } }
                        .labelStyle(.iconOnly).buttonStyle(.sjelLink).help("Remove \(bill.name)").disabled(editor.isWriting)
                }
            }
            Button("Add Bill…") { editor.sheet = .bill }.disabled(editor.isWriting)
                .accessibilityIdentifier("sjel.finance.addBill")
        }
    }
}

/// What changed last, with a way back.
struct FinanceNoticeBar: View {
    let notice: FinanceEditor.Notice
    let editor: FinanceEditor

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.m) {
            Label { Text(notice.text) } icon: {
                Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(notice.isError ? .orange : .green)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let id = notice.undoID {
                Button("Undo") { Task { await editor.undo(id) } }.disabled(editor.isWriting)
                    .accessibilityLabel("Undo: \(notice.text)").accessibilityIdentifier("sjel.finance.undo")
            }
            Button("Close", systemImage: "xmark") { editor.dismissNotice() }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Dismiss notice")
        }
        .padding(.horizontal, SjelSpacing.l).padding(.vertical, SjelSpacing.s)
        .sjelCardSurface()
        .frame(maxWidth: 760)
        .padding(.horizontal, SjelSpacing.l).padding(.vertical, SjelSpacing.s)
        .accessibilityElement(children: .contain).accessibilityLabel("Last change")
    }
}

/// The saved changes, newest first. Only the newest one that still applies can go back.
struct FinanceHistorySheet: View {
    let editor: FinanceEditor

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            Text("Recent changes").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            FinanceNote("Undo works from the newest change back, one at a time.")
            if let error = editor.history.error {
                FinanceErrorLine(error: error, hasValue: editor.history.value != nil, title: "Recent changes", isLoading: editor.history.isLoading, retry: editor.history.refresh)
            }
            if let notice = editor.notice, notice.isError { FinanceFormError(text: notice.text) }
            if let changes = editor.history.value?.changes {
                if changes.isEmpty { FinanceNote("No changes yet.") }
                ScrollView {
                    VStack(alignment: .leading, spacing: SjelSpacing.m) {
                        ForEach(changes) { change in
                            HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.m) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(change.label).fixedSize(horizontal: false, vertical: true)
                                    FinanceNote(change.undone ? "\(change.time) · Undone" : change.time)
                                }
                                .accessibilityElement(children: .combine)
                                Spacer(minLength: 0)
                                if change.canUndo {
                                    Button("Undo") { Task { await editor.undo(change.id) } }.disabled(editor.isWriting).accessibilityLabel("Undo \(change.label)")
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 360).scrollBounceBehavior(.basedOnSize).fixedSize(horizontal: false, vertical: true)
            } else if editor.history.error == nil {
                FinanceNote("Reading the changes…")
            }
            HStack {
                Spacer()
                if editor.isWriting { ProgressView().controlSize(.small).accessibilityLabel("Undoing") }
                Button("Done") { editor.sheet = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(SjelSpacing.xl)
        .frame(width: 520)
        .task { await editor.history.refresh() }
    }
}
