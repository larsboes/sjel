import SwiftUI

/// The values of a form, as the text that the web app takes. Only what differs from the record is sent.
public struct RecordDraft: Equatable, Sendable {
    public let kind: RecordKind
    public let record: SharedRecord?
    public var name: String
    public var text: String
    private var values: [String: String]
    private let before: [String: String]

    /// - Parameter values: what a new record starts with, or what a proposal wants to change.
    public init(_ kind: RecordKind, record: SharedRecord? = nil, name: String = "", text: String = "", values proposed: [String: RecordValue] = [:]) {
        (self.kind, self.record) = (kind, record)
        (self.name, self.text) = (record?.name ?? name, record?.text ?? text)
        before = kind.fields.reduce(into: [:]) { result, field in result[field.name] = Self.shown(record?.fields[field.name], field) }
        values = before
        for field in kind.fields { if let value = proposed[field.name] { values[field.name] = Self.shown(value, field) } }
    }

    public subscript(field: RecordField) -> String {
        get { values[field.name] ?? "" }
        set { values[field.name] = newValue }
    }
    public subscript(name: String) -> String {
        get { values[name] ?? "" }
        set { values[name] = newValue }
    }

    public var changes: [String: RecordValue] {
        kind.fields.reduce(into: [:]) { result, field in
            let value = self[field].trimmingCharacters(in: .whitespacesAndNewlines)
            guard value != before[field.name] ?? "" else { return }
            result[field.name] = field.kind.isList ? .words(Self.parts(value)) : .text(value)
        }
    }
    public var newName: String? { let name = name.trimmingCharacters(in: .whitespacesAndNewlines); return name.isEmpty || name == record?.name ? nil : name }
    public var newText: String? { text == record?.text ?? "" ? nil : text }
    public var hasChanges: Bool { newName != nil || newText != nil || !changes.isEmpty }
    public var canSave: Bool { hasChanges && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public static func parts(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func shown(_ value: RecordValue?, _ field: RecordField) -> String {
        guard let value else { return "" }
        if case .list = value { return value.words.map { field.isLink ? RecordValue.linkTarget($0) : $0 }.joined(separator: ", ") }
        return field.isLink ? RecordValue.linkTarget(value.text ?? "") : value.text ?? ""
    }

    @MainActor public func save(in book: RecordBook) async -> Bool {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let record else { return await book.add(name: title, values: changes, text: text, done: "Saved: \(title)") }
        return await book.save(record, values: changes, name: newName, text: newText, done: "Saved: \(title)")
    }
}

extension RecordField.Kind {
    /// The web app keeps the value as a list.
    var isList: Bool {
        switch self {
        case .days, .links, .list, .point, .records, .words: true
        default: false
        }
    }
    /// The form has an input for it. The others keep their value and are changed on their own screen.
    var isEditable: Bool {
        switch self {
        case .offset, .picture, .shelf, .links: false
        default: true
        }
    }
}

/// A form for one record of any kind, made from the field table of the web app. The first fields show at once, the others behind **More**.
public struct RecordForm: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: RecordDraft
    @State private var showsMore = false
    @State private var asksToDelete = false
    @State private var isSaving = false
    @FocusState private var isNaming: Bool
    let book: RecordBook
    let first: [String]
    let hidden: Set<String>
    let noun: String
    let hour: Int
    /// The records that a field can name, such as the goals of a task.
    let options: [RecordKind: [SharedRecord]]

    /// - Parameters:
    ///   - first: the fields that show at once, in this order. A field with a value shows too.
    ///   - noun: `Task`, for the title of a new record.
    public init(_ draft: RecordDraft, book: RecordBook, first: [String], hidden: Set<String> = [], noun: String, hour: Int, options: [RecordKind: [SharedRecord]] = [:]) {
        _draft = State(initialValue: draft)
        (self.book, self.first, self.hidden, self.noun, self.hour, self.options) = (book, first, hidden, noun, hour, options)
    }

    public var body: some View {
        let fields = draft.kind.fields.filter { !hidden.contains($0.name) && $0.kind.isEditable }
        let shown = first.compactMap { name in fields.first { $0.name == name } }
        let rest = fields.filter { !first.contains($0.name) }
        SjelForm(hour: hour) {
            Section {
                TextField(noun, text: $draft.name, axis: .vertical).font(.title3.weight(.semibold)).focused($isNaming).accessibilityIdentifier("sjel.record.name")
                TextField("Notes", text: $draft.text, axis: .vertical).lineLimit(2...10).accessibilityIdentifier("sjel.record.text")
            }
            Section { ForEach(shown) { row($0) } }
            if !rest.isEmpty {
                Section {
                    DisclosureGroup("More", isExpanded: $showsMore) { ForEach(rest) { row($0) } }
                }
            }
            if draft.record != nil {
                Section { Button("Delete \(noun)", systemImage: "trash", role: .destructive) { asksToDelete = true }.buttonStyle(.borderless).tint(.red) }
            }
        }
        .navigationTitle(draft.record == nil ? "New \(noun)" : noun)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    isSaving = true
                    Task {
                        if await draft.save(in: book) { dismiss() }
                        isSaving = false
                    }
                }
                .disabled(!draft.canSave || isSaving)
                .accessibilityIdentifier("sjel.record.save")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let problem = book.problem { SjelUndoBar(problem, isProblem: true, id: "sjel.record.problem", dismiss: book.dismiss) }
        }
        .confirmationDialog("Delete “\(draft.name)”?", isPresented: $asksToDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { if let record = draft.record, await book.delete(record) { dismiss() } }
            }
        } message: { Text("You can undo it on the page.") }
        .interactiveDismissDisabled(draft.hasChanges)
        .onAppear { if draft.record == nil, draft.name.isEmpty { isNaming = true } }
    }

    private func row(_ field: RecordField) -> some View { RecordFieldRow(field: field, value: $draft[field], options: field.of.flatMap { options[$0] } ?? []) }
}

/// One input of a `RecordForm`, for a screen that shows a few fields of a record beside other content.
public struct RecordFieldRow: View {
    let field: RecordField
    @Binding var value: String
    let options: [SharedRecord]

    public init(field: RecordField, value: Binding<String>, options: [SharedRecord] = []) { (self.field, _value, self.options) = (field, value, options) }

    public var body: some View {
        switch field.kind {
        case .choice:
            Picker(field.label, selection: $value) {
                ForEach(field.choices, id: \.self) { Text($0.isEmpty ? "None" : $0.capitalized).tag($0) }
                // The record has no value: the web app shows this one.
                if !field.choices.contains("") { Text(field.unset.isEmpty ? "None" : field.unset.capitalized).tag("") }
            }
        case .date: when([.date], read: { PlanDate.day($0) }, write: { PlanDate.text(day: $0) })
        case .moment: when([.date, .hourAndMinute], read: { PlanDate.moment($0) }, write: { PlanDate.text(moment: $0) })
        case .time:
            when([.hourAndMinute], read: { text in PlanDate.minutes(text).flatMap { Calendar.current.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: .now) } },
                 write: { PlanDate.text(time: $0) })
        case .record:
            Picker(field.label, selection: $value) {
                Text("None").tag("")
                ForEach(options) { Text($0.name).tag($0.id) }
                if !value.isEmpty, !options.contains(where: { $0.id == value }) { Text("Another one").tag(value) }
            }
        case .records: LabeledContent(field.label, value: sjelCount(RecordDraft.parts(value).count, "piece"))
        case .long: TextField(field.label, text: $value, axis: .vertical).lineLimit(2...8)
        case .whole, .number, .year: labeled.multilineTextAlignment(.trailing).keyboard(.numbers)
        case .address: labeled.keyboard(.address)
        default: labeled
        }
    }

    private var labeled: some View {
        LabeledContent(field.label) { TextField(field.label, text: $value, prompt: Text(field.unset.isEmpty ? "None" : field.unset)).multilineTextAlignment(.trailing).labelsHidden() }
    }

    @ViewBuilder private func when(_ parts: DatePickerComponents, read: @escaping (String) -> Date?, write: @escaping (Date) -> String) -> some View {
        if let date = read(value) {
            HStack {
                DatePicker(field.label, selection: Binding(get: { date }, set: { value = write($0) }), displayedComponents: parts)
                Button("Clear \(field.label)", systemImage: "xmark.circle.fill") { value = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(SjelText.secondary)
            }
        } else {
            LabeledContent(field.label) {
                Button(parts == .hourAndMinute ? "Add Time" : "Add Date") {
                    // The next full hour, so that an alert is never in the past.
                    value = write(Calendar.current.nextDate(after: .now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? .now)
                }
            }
        }
    }
}

private enum Keyboard { case numbers, address }
extension View {
    @ViewBuilder fileprivate func keyboard(_ kind: Keyboard) -> some View {
        #if os(iOS)
        switch kind {
        case .numbers: keyboardType(.decimalPad)
        case .address: keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        #else
        self
        #endif
    }
}

/// What the last change of a book did, with **Undo**, and what the web app refused.
public struct RecordBookBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let book: RecordBook

    public init(_ book: RecordBook) { self.book = book }

    public var body: some View {
        Group {
            if let problem = book.problem {
                SjelUndoBar(problem, isProblem: true, id: "sjel.book.undo", dismiss: book.dismiss)
            } else if let refused = book.refused.first {
                SjelUndoBar("Not saved: \(refused.change.name ?? refused.change.record.name). \(refused.message)", isProblem: true, id: "sjel.book.undo") {
                    Task { await book.dismissRefused(refused.id) }
                }
            } else if let last = book.last {
                SjelUndoBar(last.text, id: "sjel.book.undo", undo: last.canUndo ? { Task { await book.undo() } } : nil, dismiss: book.dismiss)
            }
        }
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        .animation(reduceMotion ? nil : SjelMotion.open, value: book.last)
        .sensoryFeedback(.success, trigger: book.last) { _, new in new != nil }
    }
}
