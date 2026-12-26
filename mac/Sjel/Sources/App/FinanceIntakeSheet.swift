import SjelKit
import SwiftUI

/// What happened to the dropped files. A file with a question shows only the fields that the command asks for.
struct FinanceIntakeSheet: View {
    let editor: FinanceEditor
    let sortPayments: () -> Void
    @State private var isDropTargeted = false

    private var intake: FinanceIntake { editor.intake ?? FinanceIntake() }

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            HStack {
                Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if editor.isWriting { ProgressView().controlSize(.small).accessibilityLabel("Checking the files") }
            }
            if let error = intake.error {
                HStack(alignment: .firstTextBaseline) {
                    FinanceFormError(text: error.message)
                    Spacer()
                    Button("Try Again") { Task { await editor.retryIntake() } }.disabled(editor.isWriting)
                }
            }
            if !intake.files.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: SjelSpacing.m) {
                        ForEach(intake.files) { file in
                            if file.id != intake.files.first?.id { Divider() }
                            FinanceIntakeRow(file: file, intake: intake, editor: editor)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 460).fixedSize(horizontal: false, vertical: true)
            }
            if intake.isWaiting { FinanceNote("A file with an open question is not imported. You can also drop its bank statement here.") }
            HStack {
                if intake.unsortedCount > 0, !intake.isWaiting {
                    Button("Sort \(sjelCount(intake.unsortedCount, "New Payment"))…", action: sortPayments)
                        .accessibilityIdentifier("sjel.finance.sortNew")
                }
                Spacer()
                // Return belongs to the open question.
                if intake.isWaiting { Button("Close") { editor.sheet = nil }.keyboardShortcut(.cancelAction) } else {
                    Button("Done") { editor.sheet = nil }.keyboardShortcut(.defaultAction)
                }
            }
            .disabled(editor.isWriting)
        }
        .padding(SjelSpacing.xl)
        .frame(width: 620)
        .interactiveDismissDisabled(editor.isWriting)
        .financeDrop(editor, isTargeted: $isDropTargeted)
    }

    private var title: String {
        if intake.files.isEmpty { return editor.isWriting ? "Checking \(sjelCount(intake.paths.count, "file"))…" : "Files" }
        return editor.isWriting ? "Checking…" : intake.isWaiting ? "Sjel needs an answer" : "Files"
    }
}

private struct FinanceIntakeRow: View {
    let file: FinanceInbox.File
    let intake: FinanceIntake
    let editor: FinanceEditor

    var body: some View {
        let fields = intake.fields(for: file)
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                Image(systemName: icon.name).foregroundStyle(icon.color).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.name).lineLimit(1).truncationMode(.middle)
                    FinanceNote([file.institution, file.outcome].compactMap { $0 }.joined(separator: " · "))
                }
                Spacer(minLength: SjelSpacing.s)
                if file.state == .imported { Text(sjelCount(file.newCount, "new payment")).monospacedDigit().fixedSize() }
            }
            .accessibilityElement(children: .combine)
            Group {
                // The questions replace the message, which explains them for the terminal.
                if file.state == .failed { FinanceFormError(text: file.message) } else if ![.needs, .known].contains(file.state), !detail.isEmpty { FinanceNote(detail) }
                if !fields.isEmpty { FinanceAnswerForm(file: file, fields: fields, accounts: intake.accounts, editor: editor, earlier: intake.answers[file.path]) }
            }
            .padding(.leading, 18 + SjelSpacing.s)
        }
    }

    /// The count stands on the right, so the first sentence of an import repeats it.
    private var detail: String {
        guard file.state == .imported, let end = file.message.range(of: ". ") else { return file.state == .imported ? "" : file.message }
        return String(file.message[end.upperBound...])
    }

    private var icon: (name: String, color: Color) {
        switch file.state {
        case .imported, .filed: ("checkmark.circle.fill", .green)
        case .known: ("checkmark.circle", .secondary)
        case .needs: ("questionmark.circle.fill", .orange)
        case .ready, .file: ("clock", .secondary)
        case .failed: ("exclamationmark.triangle.fill", .orange)
        case .unknown: ("questionmark.circle", .secondary)
        }
    }
}

/// The fields for the open questions of one file. The typed text stays after a failed check.
struct FinanceAnswerForm: View {
    let file: FinanceInbox.File
    let fields: [FinanceInbox.Question]
    let accounts: [FinanceInbox.Account]
    let editor: FinanceEditor
    @State private var account: String?
    @State private var from: Date
    @State private var to: Date
    @State private var opening: String
    @State private var closing: String
    @State private var error: String?

    init(file: FinanceInbox.File, fields: [FinanceInbox.Question], accounts: [FinanceInbox.Account], editor: FinanceEditor, earlier: FinanceIntake.Answer? = nil) {
        self.file = file
        self.fields = fields
        self.accounts = accounts
        self.editor = editor
        let isDebt = (earlier?.account ?? file.account).map(FinanceInbox.isDebt) ?? false
        func typed(_ balance: String?) -> String { balance.map { isDebt ? FinanceAmountInput.negated($0) : $0 } ?? "" }
        _account = State(initialValue: earlier?.account)
        _from = State(initialValue: FinanceDay.date(earlier?.periodStart ?? file.period?.from) ?? .now)
        _to = State(initialValue: FinanceDay.date(earlier?.periodEnd ?? file.period?.to) ?? .now)
        _opening = State(initialValue: typed(earlier?.openingEur))
        _closing = State(initialValue: typed(earlier?.closingEur))
    }

    private var isDebt: Bool { (account ?? file.account).map(FinanceInbox.isDebt) ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            if fields.contains(.account) {
                row("Which account is this?") {
                    Picker("Which account is this?", selection: $account) {
                        Text("Choose…").tag(String?.none)
                        ForEach(accounts) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            if fields.contains(.period) {
                row("First day of the statement") { DatePicker("First day of the statement", selection: $from, displayedComponents: .date).labelsHidden() }
                row("Last day of the statement") { DatePicker("Last day of the statement", selection: $to, displayedComponents: .date).labelsHidden() }
                FinanceNote("Preset to the first and last payment. Use the dates on the statement.")
            }
            if fields.contains(.balances) {
                FinanceField(label: isDebt ? "You owed at the start" : "Balance at the start", text: $opening)
                FinanceField(label: isDebt ? "You owe at the end" : "Balance at the end", text: $closing)
                if isDebt { FinanceNote("Type the amount without a sign. Put a minus in front if the card had a credit.") }
            }
            if fields.contains(.matches) { matches }
            if let error { FinanceFormError(text: error) }
            HStack {
                Spacer()
                Button(fields.contains(.matches) ? "They Are the Same" : "Import") { send() }
                    .keyboardShortcut(.defaultAction).disabled(!isComplete)
                    .accessibilityLabel(fields.contains(.matches) ? "They are the same, import \(file.name)" : "Import \(file.name)")
            }
        }
        .padding(SjelSpacing.m)
        .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
        .disabled(editor.isWriting)
    }

    @ViewBuilder private var matches: some View {
        Text("\(sjelCount(file.matches.count, "payment")) may be in Sjel already. Are these the same?").fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
        ForEach(Array(file.matches.enumerated()), id: \.offset) { _, match in
            VStack(alignment: .leading, spacing: 1) {
                FinanceColumns(title: match.incoming, cells: [euros(match.amountEur)], widths: [105])
                FinanceNote("\(fullDay(match.date)) · In Sjel: \(match.existing)")
            }
            .accessibilityElement(children: .combine)
        }
        FinanceNote("If one of them is a different payment, close this window. The file then stays out.")
    }

    private func row(_ label: String, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(label).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
            control()
        }
    }

    private var isComplete: Bool {
        (!fields.contains(.account) || account != nil) && (!fields.contains(.balances) || !opening.isEmpty && !closing.isEmpty)
    }

    private func send() {
        switch Self.answer(fields: fields, account: account, from: from, to: to, opening: opening, closing: closing, isDebt: isDebt) {
        case .failure(let failure): error = failure.message
        case .success(let answer):
            error = nil
            Task { await editor.answer(file.path, with: answer) }
        }
    }

    /// The answer to the open questions. The balance of a card is what the owner owes, with the sign turned.
    static func answer(fields: [FinanceInbox.Question], account: String?, from: Date, to: Date, opening: String, closing: String,
                       isDebt: Bool) -> Result<FinanceIntake.Answer, FinanceAmountInput.Invalid> {
        var answer = FinanceIntake.Answer(), reader = FinanceFieldReader()
        if fields.contains(.account) { answer.account = account }
        if fields.contains(.period) {
            answer.periodStart = FinanceDay.text(from)
            answer.periodEnd = FinanceDay.text(to)
        }
        if fields.contains(.balances) {
            let start = reader.read(opening, "At the start", signed: true), end = reader.read(closing, "At the end", signed: true)
            if let error = reader.error { return .failure(.init(message: error)) }
            answer.openingEur = isDebt ? start.map(FinanceAmountInput.negated) : start
            answer.closingEur = isDebt ? end.map(FinanceAmountInput.negated) : end
        }
        if fields.contains(.matches) { answer.acceptMatches = true }
        return .success(answer)
    }
}

extension View {
    /// Takes files anywhere on the view. The command tells the owner about a file that it cannot read.
    func financeDrop(_ editor: FinanceEditor, isTargeted: Binding<Bool>) -> some View {
        dropDestination(for: URL.self) { urls, _ in
            guard !editor.isWriting, urls.contains(where: \.isFileURL) else { return false }
            Task { await editor.add(urls) }
            return true
        } isTargeted: { isTargeted.wrappedValue = $0 && !editor.isWriting }
        .overlay {
            if isTargeted.wrappedValue {
                RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
                    .padding(SjelSpacing.m)
                    .allowsHitTesting(false)
            }
        }
    }
}
