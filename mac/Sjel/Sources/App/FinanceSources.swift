import AppKit
import SjelKit
import SwiftUI

/// `finance sources --json`: how each account gets its data, how old that is and the next step.
struct FinanceSources: Decodable, Equatable, Sendable {
    struct Step: Decodable, Equatable, Sendable {
        /// add_file, fetch, edit, command, file or none.
        let action: String
        let text: String
        /// Run it from the repo root.
        let command: String?
    }

    struct Source: Decodable, Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        let institution: String?
        let how: String
        let asOf: String?
        let daysOld: Int?
        /// current, stale or missing.
        let state: String
        /// Nil while the data is current.
        let next: Step?

        var age: String {
            guard let asOf, let daysOld else { return "no data yet" }
            return "data from \(fullDay(asOf)) · \(daysOld == 0 ? "today" : "\(sjelCount(daysOld, "day")) old")"
        }
    }

    let asOf: String
    /// What needs the owner first, then the oldest data.
    let sources: [Source]

    static func decode(_ data: Data) throws -> FinanceSources { try FinanceCLI.decoder.decode(FinanceSources.self, from: data) }

    var due: [Source] { sources.filter { $0.next != nil } }
    var current: [Source] { sources.filter { $0.next == nil } }
}

/// The sources with old or missing data and what to do. The others stay folded.
struct FinanceSourcesSection: View {
    let sources: FinanceSources
    let editor: FinanceEditor
    @State var showsCurrent = false
    @State private var copied: String?

    var body: some View {
        ForEach(sources.due) { source in
            VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.s) {
                    Image(systemName: source.state == "missing" ? "questionmark.circle" : "clock.badge.exclamationmark").foregroundStyle(.orange)
                        .frame(width: 20).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(source.name)
                        FinanceNote("\(source.how) · \(source.age)")
                        if let next = source.next { Text(next.text).fixedSize(horizontal: false, vertical: true) }
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: SjelSpacing.s)
                    button(source)
                }
            }
            Divider()
        }
        if !sources.current.isEmpty {
            DisclosureGroup(isExpanded: $showsCurrent) {
                VStack(spacing: SjelSpacing.s) {
                    ForEach(sources.current) { source in
                        FinanceColumns(title: source.name, subtitle: "\(source.how) · \(source.age)", cells: [], widths: []).accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, SjelSpacing.s)
            } label: {
                Label { Text("\(sjelCount(sources.current.count, "source")) up to date") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
            }
        }
        if sources.sources.isEmpty { FinanceNote("Add a bank export to start the ledger.") }
    }

    @ViewBuilder private func button(_ source: FinanceSources.Source) -> some View {
        if let next = source.next {
            if next.action == "add_file" {
                Button("Add File…") { editor.isChoosingFiles = true }.disabled(editor.isWriting).accessibilityLabel("Add a file for \(source.name)")
            } else if next.action == "edit", let account = editor.values.value?.accounts.first(where: { $0.id == source.id }) {
                Button("Enter Value…") { editor.sheet = .account(account, isDebt: account.valueEur.hasPrefix("-")) }.disabled(editor.isWriting)
                    .accessibilityLabel("Enter the value of \(source.name)")
            } else if let command = next.command {
                Button(copied == source.id ? "Copied" : "Copy Command") { copy(command, of: source.id) }.help("Run it from ~/Developer/sjel: \(command)")
                    .accessibilityLabel(copied == source.id ? "Copied" : "Copy the command for \(source.name)")
            }
        }
    }

    private func copy(_ command: String, of id: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = id
        Task { try? await Task.sleep(for: .seconds(2)); if copied == id { copied = nil } }
    }
}
