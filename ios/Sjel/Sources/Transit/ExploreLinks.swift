import SjelKit
import SwiftUI

/// A sheet for reviewing suggested film matches or linking records by hand.
/// It only works with the public part of the travel copy, even if People is on.
struct ExploreLinks: View {
    let model: SavedAnswerModel<ExploreSnapshot>
    let id: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var target = ""
    @State private var undo: ExploreEdit?
    @State private var busy = false
    @State private var notice: String?
    @State private var problem: String?

    private struct Option: Identifiable {
        let record: ExploreSnapshot.Node
        let edit: ExploreEdit
        let reason: String?
        var id: String { record.id }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let copy = model.answer, let node = copy.nodes[id] {
                    form(copy, node: node)
                        .navigationTitle(node.label)
                } else {
                    ContentUnavailableView("Record Unavailable", systemImage: "link",
                                           description: Text(model.problem?.localizedDescription ?? "The record has changed."))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func form(_ copy: ExploreSnapshot, node: ExploreSnapshot.Node) -> some View {
        let enabled = copy.edits != nil && model.problem == nil && !copy.isOld()
        let kinds = ["film", "trip", "place"].filter { $0 != node.kind }
        let first = copy.suggestions.first { $0.from == node.id }
        let preferred = first.flatMap { copy.nodes[$0.to]?.kind }
        let kind = target.isEmpty ? preferred ?? kinds[0] : target
        let matches = options(copy, anchor: node, kind: kind)
        let suggested = matches.filter { $0.edit.active && $0.reason != nil }
        let linked = matches.filter { !$0.edit.active }
        let other = matches.filter { $0.edit.active && $0.reason == nil }
        return List {
            if !enabled {
                Section {
                    AnswerLine(model: model)
                    Text("Refresh online to change links.")
                    Button("Refresh") { Task { await model.refresh() } }
                }
            } else {
                Picker("Connect to", selection: Binding(get: { kind }, set: { target = $0; search = "" })) {
                    ForEach(kinds, id: \.self) { value in
                        let count = copy.suggestions.count {
                            ($0.from == id && copy.nodes[$0.to]?.kind == value) || ($0.to == id && copy.nodes[$0.from]?.kind == value)
                        }
                        let title = value.capitalized + "s"
                        Text(count == 0 ? title : "\(title) (\(count))").tag(value)
                    }
                }
                .pickerStyle(.segmented)
                if !suggested.isEmpty { section("Suggested", options: suggested) }
                if !linked.isEmpty { section("Linked", options: linked) }
                if !other.isEmpty { section("Add a link", options: other) }
                if matches.isEmpty { ContentUnavailableView("No Matches", systemImage: "magnifyingglass") }
            }
        }
        .searchable(text: $search, prompt: "Search \(kind)s")
        .scrollDismissesKeyboard(.immediately)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .padding().frame(maxWidth: .infinity).background(.bar)
            } else if let notice {
                HStack {
                    Label(notice, systemImage: "checkmark.circle")
                    Spacer()
                    if let undo, enabled, copy.canSend(undo) {
                        Button("Undo") { save(undo, undoing: true) }
                            .buttonStyle(.bordered)
                    }
                }
                .padding().background(.bar)
            }
        }
        .disabled(busy)
        .overlay { if busy { ProgressView().padding().glassEffect() } }
    }

    private func options(_ copy: ExploreSnapshot, anchor: ExploreSnapshot.Node, kind: String) -> [Option] {
        let related = copy.suggestions.filter { $0.from == id || $0.to == id }
        return copy.results(year: nil, search: search).compactMap { node in
            guard node.kind == kind, let edit = copy.edit(anchor, node) else { return nil }
            let reason = related.first { $0.from == edit.from && $0.to == edit.to }?.reason
            return Option(record: node, edit: edit, reason: reason)
        }
    }

    private func section(_ title: String, options: [Option]) -> some View {
        Section(title) {
            ForEach(options) { option in
                let action = option.edit.active ? (option.edit.relation == "savedPlace" ? "Save for trip" : "Link") : "Unlink"
                LabeledContent {
                    Button(action) { target = option.record.kind; save(option.edit) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("\(action) \(option.record.label)")
                } label: {
                    Text(option.record.label)
                    Text(option.record.subtitle)
                    if let reason = option.reason, option.edit.active { Text(reason).foregroundStyle(Color.accentColor) }
                }
            }
        }
    }

    private func save(_ change: ExploreEdit, undoing: Bool = false) {
        guard !busy, model.problem == nil, model.answer?.canSend(change) == true else { return }
        busy = true
        notice = nil
        problem = nil
        undo = nil
        Task {
            defer { busy = false }
            do {
                let reverse = try await change.save()
                await model.refresh()
                if model.problem == nil && model.answer?.canSend(reverse) != true {
                    problem = ExploreEdit.Failure.changed.localizedDescription
                } else {
                    undo = undoing ? nil : reverse
                    notice = undoing ? "Change undone" : (change.active ? "Link saved" : "Link removed")
                }
            } catch {
                problem = error.localizedDescription
                await model.refresh()
            }
        }
    }
}
