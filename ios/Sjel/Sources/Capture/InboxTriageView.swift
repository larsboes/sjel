import SjelKit
import SwiftUI
import UIKit

/// The notes in the inbox of the vault, with the actions that sort them. Each action can be taken back.
@MainActor @Observable
final class InboxModel {
    enum Page: Equatable {
        case loading
        case notes([Vault.InboxNote])
        case unreadable(String)
    }

    /// What the last action did. Without `change` it is a problem.
    struct Notice: Equatable {
        let text: String
        var change: Vault.InboxMove?
    }

    private(set) var page = Page.loading
    private(set) var deleted: [Vault.InboxNote] = []
    private(set) var notice: Notice?

    func load(_ vault: Vault) async {
        do {
            page = .notes(try await vault.inboxItemsAsync())
            deleted = try await vault.deletedInboxItemsAsync()
        } catch { page = .unreadable(error.localizedDescription) }
    }

    func move(_ note: Vault.InboxNote, _ action: Vault.InboxAction, in vault: Vault) async {
        await run(vault) {
            let change = try await vault.moveInboxItemAsync(note.id, action)
            let done = switch action {
            case .archive: "Archived"
            case .delete: "Deleted"
            case .file: "Filed to \((change.to as NSString).deletingLastPathComponent)"
            }
            return Notice(text: "\(done): \(note.title)", change: change)
        }
    }

    func undo(in vault: Vault) async {
        guard let change = notice?.change else { return }
        await run(vault) { try await vault.undoInboxMove(change); return nil }
    }

    /// Takes a deleted note out of the trash folder.
    func restore(_ note: Vault.InboxNote, in vault: Vault) async {
        let change = Vault.InboxMove(from: String(note.id.dropFirst(Vault.trashFolder.count + 1)), to: note.id)
        await run(vault) { try await vault.undoInboxMove(change); return nil }
    }

    func dismissNotice() { notice = nil }

    private func run(_ vault: Vault, _ body: () async throws -> Notice?) async {
        do { notice = try await body() } catch { notice = Notice(text: error.localizedDescription) }
        await load(vault)
    }
}

/// Fast triage for notes in `Resources/Inbox/` and `Resources/Inbox/Reels/`.
struct InboxTriageView: View {
    @Environment(Vault.self) private var vault
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = InboxModel()
    @State private var selected: Vault.InboxNote?

    var body: some View {
        List {
            switch model.page {
            case .loading: ProgressView("Reading the inbox…").frame(maxWidth: .infinity).listRowBackground(Color.clear)
            case .unreadable(let reason):
                ContentUnavailableView {
                    Label("The inbox cannot be read", systemImage: "exclamationmark.triangle")
                } description: { Text(reason) } actions: {
                    Button("Try Again") { Task { await model.load(vault) } }.buttonStyle(.sjelProminent)
                }
                .listRowBackground(Color.clear)
            case .notes(let notes):
                if notes.isEmpty {
                    ContentUnavailableView("Inbox Clear", systemImage: "tray", description: Text("Notes from Quick Capture and Save Reel appear here."))
                        .listRowBackground(Color.clear)
                } else {
                    Section { ForEach(notes) { row($0) } }
                }
                if !model.deleted.isEmpty {
                    Section {
                        NavigationLink { DeletedNotesView(model: model) } label: { LabeledContent("Recently Deleted", value: "\(model.deleted.count)") }
                            .accessibilityIdentifier("sjel.inbox.deleted")
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .smooth, value: model.page)
        .safeAreaInset(edge: .bottom) { InboxNoticeBar(model: model) }
        .scrollContentBackground(.hidden)
        .sjelBackdrop(hour: TodayClock.hour)
        .navigationTitle("Inbox")
        .task {
            OnDeviceIntelligence.prewarmInboxTriage()
            await model.load(vault)
        }
        .refreshable { await model.load(vault) }
        .sheet(item: $selected) { item in
            InboxNoteDetailSheet(item: item, loadContent: { (try? await vault.readNoteAsync(item.id)) ?? item.preview }) { action in
                selected = nil
                Task { await model.move(item, action, in: vault) }
            }
        }
    }

    private func row(_ item: Vault.InboxNote) -> some View {
        Button { selected = item } label: { InboxRow(item: item) }
            .buttonStyle(.plain)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !item.collectsCaptures {
                    Button("Delete", systemImage: "trash", role: .destructive) { Task { await model.move(item, .delete, in: vault) } }
                    Button("Archive", systemImage: "archivebox") { Task { await model.move(item, .archive, in: vault) } }.tint(.accentColor)
                }
            }
    }
}

private struct InboxRow: View {
    let item: Vault.InboxNote

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(item.title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                Spacer()
                Text(item.badge)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.fill.tertiary, in: Capsule())
            }
            if !item.preview.isEmpty {
                Text(item.preview).font(.subheadline).foregroundStyle(SjelText.secondary).lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct InboxNoticeBar: View {
    @Environment(Vault.self) private var vault
    let model: InboxModel

    var body: some View {
        if let notice = model.notice {
            SjelUndoBar(notice.text, isProblem: notice.change == nil, id: "sjel.inbox.undo",
                        undo: notice.change == nil ? nil : { Task { await model.undo(in: vault) } }, dismiss: model.dismissNotice)
        }
    }
}

/// The notes in the trash folder of the vault. Sjel never removes them.
private struct DeletedNotesView: View {
    @Environment(Vault.self) private var vault
    let model: InboxModel

    var body: some View {
        List {
            Section {
                ForEach(model.deleted) { note in
                    HStack(spacing: SjelSpacing.m) {
                        InboxRow(item: note)
                        Button("Restore") { Task { await model.restore(note, in: vault) } }
                            .buttonStyle(.glass)
                            .accessibilityLabel("Restore \(note.title)")
                    }
                }
            } footer: { Text("Deleted notes stay in the folder \(Vault.trashFolder) of your vault. Obsidian does not show this folder.") }
        }
        .safeAreaInset(edge: .bottom) { InboxNoticeBar(model: model) }
        .overlay { if model.deleted.isEmpty { ContentUnavailableView("No Deleted Notes", systemImage: "trash") } }
        .scrollContentBackground(.hidden)
        .sjelBackdrop(hour: TodayClock.hour)
        .navigationTitle("Recently Deleted")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension Vault.InboxNote {
    var badge: String { collectsCaptures ? "Quick captures" : folder }
}

/// The suggestion for a note arrives in parts. A redraw of an open menu loses the tap on a folder, so this one never
/// changes. `file` reads the suggestion at the tap.
private struct FileMenu: View, Equatable {
    let file: (String) -> Void

    nonisolated static func == (_: Self, _: Self) -> Bool { true }

    var body: some View {
        Menu("File to…", systemImage: "folder") {
            ForEach(OnDeviceIntelligence.inboxDestinationFolders, id: \.self) { folder in
                Button(folder) { file(folder) }
            }
        }
        .accessibilityIdentifier("sjel.inbox.fileTo")
    }
}

private struct InboxNoteDetailSheet: View {
    let item: Vault.InboxNote
    let loadContent: () async -> String
    let onMove: (Vault.InboxAction) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var content: String = ""
    @State private var suggestion: OnDeviceIntelligence.InboxTriageSuggestion?
    @State private var loadingSuggestion = false
    @State private var copiedFeedback = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text(item.badge)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.fill.tertiary, in: Capsule())
                        Text(item.modified.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(SjelText.secondary)
                    }

                    if item.collectsCaptures {
                        Text("New captures are added here, so this note stays in the inbox.")
                            .font(.subheadline).foregroundStyle(SjelText.secondary)
                    } else {
                        triageSuggestionCard
                    }

                    Text(content.isEmpty ? "(Empty note)" : content)
                        .font(.body)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: item.id) {
                await loadSuggestion()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(item.collectsCaptures ? "Done" : "Keep") { dismiss() }
                }
                if !item.collectsCaptures {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button(role: .destructive) {
                            onMove(.delete)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Spacer()
                        FileMenu { folder in
                            onMove(.file(folder: folder, title: suggestion?.title ?? item.title, tags: suggestion?.tags ?? []))
                        }
                        .equatable()
                        Spacer()
                        // It keeps its look when the suggestion arrives, so the bar stays as it is.
                        Button {
                            onMove(.archive)
                        } label: {
                            Label("Archive", systemImage: "archivebox")
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var triageSuggestionCard: some View {
        if loadingSuggestion && suggestion == nil {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Suggesting title & destination…")
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
        } else if let suggestion {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Label(
                        suggestion.isOnDeviceModel ? "On-Device Triage" : "Quick Triage",
                        systemImage: "sparkles"
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SjelText.secondary)
                    Spacer()
                    Label(suggestion.destinationFolder, systemImage: "folder")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.tint.opacity(0.14), in: Capsule())
                        .foregroundStyle(.tint)
                }

                Text(suggestion.title)
                    .font(.subheadline.weight(.semibold))

                if suggestion.summary != suggestion.title {
                    Text(suggestion.summary)
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                }

                if !suggestion.tags.isEmpty {
                    Text(suggestion.tags.map { "#\($0)" }.joined(separator: " "))
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                }

                HStack(spacing: 8) {
                    Button {
                        onMove(.file(folder: suggestion.destinationFolder, title: suggestion.title, tags: suggestion.tags))
                    } label: {
                        Label("File to \(suggestion.destinationFolder)", systemImage: "folder.badge.plus")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.sjelProminent)
                    .controlSize(.small)

                    Button {
                        UIPasteboard.general.string = suggestion.clipboardSummary
                        copiedFeedback = true
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedFeedback = false
                        }
                    } label: {
                        Label(copiedFeedback ? "Copied" : "Copy", systemImage: copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
        }
    }

    private func loadSuggestion() async {
        loadingSuggestion = true
        defer { loadingSuggestion = false }
        let loaded = await loadContent()
        content = loaded
        guard !item.collectsCaptures else { return }
        suggestion = await OnDeviceIntelligence.streamInboxTriage(for: loaded, currentTitle: item.title) { partial in
            suggestion = partial
        }
    }
}
