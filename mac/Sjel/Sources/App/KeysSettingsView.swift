import SjelKit
import SwiftUI

/// One API key in the keychain, as `shell/keys list --json` gives it. The value never comes into the app again after it was saved.
struct SavedKey: Decodable, Identifiable, Equatable {
    var id, title: String
    var usedBy = ""
    var isVariable = false
    /// The words for the account that the key also needs.
    var accountName: String?
    var getIt: URL?
    /// Why a saved key cannot change.
    var locked: String?
    var saved = false
    var savedOn: String?
}

@MainActor @Observable
final class KeysModel {
    private(set) var keys: [SavedKey]?
    private(set) var problem: String?
    private let run: @Sendable ([String], Data?) async throws -> Subprocess.Output

    init(run: @escaping @Sendable ([String], Data?) async throws -> Subprocess.Output = { arguments, input in
        try await Subprocess.python([SjelPaths.repoRoot.appending(path: "shell/keys").path] + arguments, input: input)
    }) { self.run = run }

    func load() async {
        guard let data = await answer(["list", "--json"]) else { return }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { keys = try decoder.decode([SavedKey].self, from: data) } catch { problem = "The list of keys is unreadable." }
    }

    /// True when the keychain has it.
    func save(_ id: String, account: String, value: String) async -> Bool {
        guard await answer(["set", id] + (account.isEmpty ? [] : ["--account", account]), input: Data(value.utf8)) != nil else { return false }
        await load()
        return true
    }

    func remove(_ key: SavedKey) async {
        guard await answer(["remove", key.id]) != nil else { return }
        await load()
    }

    private func answer(_ arguments: [String], input: Data? = nil) async -> Data? {
        problem = nil
        do {
            let output = try await run(arguments, input)
            if output.exitCode == 0 { return output.stdout }
            let words = output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            problem = words.hasPrefix("error: ") ? String(words.dropFirst(7)) : "The command shell/keys failed."
        } catch { problem = error.localizedDescription }
        return nil
    }
}

struct KeysSettingsView: View {
    @State private var model: KeysModel
    private let settings: ConnectionSettings
    @State private var editing: SavedKey?
    @State private var removing: SavedKey?

    init(model: KeysModel = KeysModel(), settings: ConnectionSettings = .shared) {
        _model = State(initialValue: model)
        self.settings = settings
    }

    var body: some View {
        form
            .task { await settings.readAccount(check: settings.gmail == .waiting) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if settings.gmail == .waiting { Task { await settings.readAccount(check: true) } }
            }
            .task { if model.keys == nil { await model.load() } }
            .sheet(item: $editing) { KeyEditor(key: $0, model: model) }
            .confirmationDialog("Remove \(removing?.title ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                presenting: removing) { key in
                Button("Remove", role: .destructive) { Task { await model.remove(key) } }
            } message: { key in
                Text(key.isVariable ? "New terminals no longer have it. This cannot be undone." : "\(key.usedBy) stops working until you set it again. This cannot be undone.")
            }
    }

    var form: some View {
        Form {
            ConnectionSection(settings: settings)
            content
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var content: some View {
        let keys = model.keys ?? []
        if let problem = model.problem { Section { Label(problem, systemImage: "exclamationmark.circle").foregroundStyle(.orange) } }
        let services = keys.filter { !$0.isVariable }
        if !services.isEmpty { Section("Keys used by Sjel") { ForEach(services, content: row) } }
        Section {
            ForEach(keys.filter(\.isVariable), content: row)
            Button("Add Key…", systemImage: "plus") { editing = SavedKey(id: "", title: "New key", isVariable: true) }
        } header: {
            Text("Terminal and agents")
        } footer: {
            Text("Every new terminal gets these as environment variables, and so does each agent that starts there. Add only keys that an agent may use. Sjel never shows a saved value.")
        }
    }

    private func row(_ key: SavedKey) -> some View {
        LabeledContent {
            HStack {
                if key.locked == nil || !key.saved { Button(key.saved ? "Replace…" : "Set…") { editing = key }.accessibilityLabel("\(key.saved ? "Replace" : "Set") \(key.title)") }
                if key.saved, key.locked == nil {
                    Button("Remove", systemImage: "trash") { removing = key }.labelStyle(.iconOnly).accessibilityLabel("Remove \(key.title)").help("Remove")
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(key.title)
                if !key.usedBy.isEmpty { Text(key.usedBy).font(.callout).foregroundStyle(SjelText.secondary) }
                Label(key.saved ? "Saved\(key.savedOn.map { " \($0)" } ?? "")" : "Not set", systemImage: key.saved ? "checkmark.circle" : "circle.dotted")
                    .font(.callout).foregroundStyle(key.saved ? .green : .secondary)
                if key.saved, let locked = key.locked { Text(locked).font(.callout).foregroundStyle(SjelText.secondary) }
            }
        }
    }
}

private struct KeyEditor: View {
    @Environment(\.dismiss) private var dismiss
    let key: SavedKey
    let model: KeysModel
    @State private var name = ""
    @State private var account = ""
    @State private var value = ""
    @State private var isSaving = false

    private var isNew: Bool { key.id.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            Text(key.title).font(.headline)
            if isNew { TextField("Name, such as EXAMPLE_KEY", text: $name).font(.body.monospaced()) }
            if let accountName = key.accountName { TextField(accountName, text: $account) }
            SecureField("Paste the key", text: $value)
            if let url = key.getIt { Link("Open the page where you get it", destination: url).font(.callout) }
            if let problem = model.problem { Text(problem).font(.callout).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    isSaving = true
                    Task {
                        if await model.save(isNew ? name.trimmingCharacters(in: .whitespaces) : key.id, account: account, value: value) { dismiss() }
                        isSaving = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(value.isEmpty || isSaving || (isNew && name.isEmpty) || (key.accountName != nil && account.isEmpty))
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(SjelSpacing.l)
        .frame(width: 420)
    }
}
