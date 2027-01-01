import Foundation
import SwiftUI
import SjelKit

struct SecurityRemediationPreviewSheet: View {
    let action: SecurityRemediationAction
    let onApplied: (String, SecurityScanScope) -> Void
    @Environment(\.dismiss) private var dismiss

    init(
        action: SecurityRemediationAction,
        onApplied: @escaping (String, SecurityScanScope) -> Void
    ) {
        self.action = action
        self.onApplied = onApplied
    }

    @State private var loading = true
    @State private var applying = false
    @State private var runTests = true
    @State private var preview: RemediationPreviewResult?
    @State private var error: String?
    @State private var progress: UpdateProgress?
    @State private var resultMessage: String?
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(action.title, systemImage: "wrench.and.screwdriver")
                    .font(.headline)
                Spacer()
            }

            if let progress {
                UpdateProgressView(progress: progress, resultMessage: resultMessage)
                if let error {
                    StatusLabel(error, tint: .red).font(.callout)
                }
            } else if loading {
                ProgressView("Preparing preview…")
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if let error {
                StatusLabel(error, tint: .red).font(.callout)
            } else if let preview {
                Text(preview.summary)
                    .font(.subheadline.weight(.medium))

                if !preview.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(preview.warnings, id: \.self) { warning in
                            StatusLabel(warning, systemImage: "exclamationmark.triangle.fill", tint: .orange).font(.callout)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                }

                DisclosureGroup("Show technical details & commands", isExpanded: $showDetails) {
                    ScrollView {
                        Text(preview.detailText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding(10)
                    }
                    .frame(minHeight: 120, maxHeight: 240)
                    .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                    .padding(.top, 4)
                }
                .font(.caption.weight(.medium))

                if action.supportsSmokeTest && preview.changed {
                    Toggle("Run each project’s test or build script before and after; roll back on a new failure", isOn: $runTests)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }

                if preview.changed {
                    Label(preview.reversibleNote, systemImage: "arrow.uturn.backward.circle")
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                }
            }

            HStack {
                if progress != nil && !applying {
                    Spacer()
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.glassProminent)
                } else {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(applying)
                Spacer()
                if applying {
                    ProgressView().controlSize(.small)
                }
                Button(applying ? "Updating…" : applyButtonLabel) {
                    applyNow()
                }
                .buttonStyle(.glassProminent)
                .disabled(loading || applying || preview == nil || preview?.changed == false)
                }
            }
        }
        .padding(20)
        .buttonStyle(.glass)
        .frame(width: 580)
        .task {
            do {
                let loaded = try await SecurityRemediationRunner.preview(action)
                preview = loaded
                if !loaded.changed { showDetails = true }
            } catch {
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    private var applyButtonLabel: String {
        switch action {
        case .brewUpgrade, .uvToolUpgrade, .projectUpdate, .updateAll: "Apply Update"
        case .npmGlobalAction(_, let u), .bunGlobalAction(_, let u): u ? "Uninstall" : "Apply Update"
        case .brewUninstall, .uvToolUninstall, .uvPythonUninstall: "Uninstall"
        case .brewAutoremove: "Remove Orphans"
        case .brewInstall: "Install"
        case .trashApp, .trashLaunchAgent: "Move to Trash"
        case .cleanProjectCaches: "Reclaim Caches"
        default: "Apply Fix"
        }
    }

    private func applyNow() {
        applying = true
        error = nil
        guard case .updateAll = action else {
            Task {
                do {
                    let message = try await SecurityRemediationRunner.apply(
                        action,
                        runTests: action.supportsSmokeTest && runTests
                    )
                    onApplied(message, action.followUpScanScope)
                    dismiss()
                } catch {
                    self.error = error.localizedDescription
                    applying = false
                }
            }
            return
        }
        // Update All runs for minutes: show a live checklist and keep the results on screen.
        let file = FileManager.default.temporaryDirectory.appending(path: "sjel-update-progress-\(UUID()).json")
        progress = .starting
        let poller = Task {
            while !Task.isCancelled {
                if let data = try? Data(contentsOf: file),
                   let snapshot = try? JSONDecoder().decode(UpdateProgress.self, from: data) {
                    progress = snapshot
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        Task {
            do {
                let message = try await SecurityRemediationRunner.apply(
                    action,
                    runTests: action.supportsSmokeTest && runTests,
                    progressFile: file
                )
                resultMessage = message
                onApplied(message, action.followUpScanScope)
            } catch {
                self.error = error.localizedDescription
            }
            poller.cancel()
            if let data = try? Data(contentsOf: file),
               let snapshot = try? JSONDecoder().decode(UpdateProgress.self, from: data) {
                progress = snapshot
            }
            try? FileManager.default.removeItem(at: file)
            applying = false
        }
    }
}

struct VerdictDraft: Decodable, Sendable {
    let version: String
    let counts: [String: Int]
    let usage: [String]
    let suggestedNotes: String

    enum CodingKeys: String, CodingKey {
        case version, counts, usage
        case suggestedNotes = "suggested_notes"
    }

    /// "1 high · 10 medium", most severe first.
    var countsLine: String {
        ["critical", "high", "medium", "low", "unknown"].compactMap { sev in counts[sev].map { "\($0) \(sev)" } }
            .joined(separator: " · ")
    }
}

struct SecurityVerdictSheet: View {
    let targetName: String
    let existing: SecurityVerdict?
    let onSaved: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var verdict: String
    @State private var notes: String
    @State private var useRevisitDate = false
    @State private var revisitDate = Calendar.current.date(byAdding: .day, value: 90, to: Date()) ?? Date()
    @State private var saving = false
    @State private var error: String?
    @State private var draft: VerdictDraft?
    @State private var pinVersion = true

    private static let verdicts = ["ok", "accept", "update", "replace", "audit"]

    init(targetName: String, existing: SecurityVerdict?, onSaved: @escaping (String) -> Void) {
        self.targetName = targetName
        self.existing = existing
        self.onSaved = onSaved
        _verdict = State(initialValue: existing?.verdict ?? "accept")
        _notes = State(initialValue: existing?.why ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Record Verdict · \(targetName)")
                .font(.headline)

            if let draft {
                VStack(alignment: .leading, spacing: 3) {
                    Text([draft.version.isEmpty ? nil : "Version \(draft.version)", draft.countsLine.isEmpty ? nil : draft.countsLine]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption.weight(.semibold))
                    ForEach(draft.usage, id: \.self) { fact in
                        Label(fact, systemImage: "info.circle").font(.caption)
                    }
                }
                .foregroundStyle(SjelText.secondary)
                .accessibilityElement(children: .combine)
            } else {
                ProgressView().controlSize(.small)
            }

            Picker("Verdict", selection: $verdict) {
                ForEach(Self.verdicts, id: \.self) { v in
                    Text(v).tag(v)
                }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 4) {
                Text("Reason / Evidence")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(SjelText.secondary)
                TextField("e.g., bundled ffmpeg unused by CLI", text: $notes, axis: .vertical)
                    .lineLimit(2...6)
                    .textFieldStyle(.roundedBorder)
                if let draft, !draft.suggestedNotes.isEmpty, notes != draft.suggestedNotes {
                    Button("Use the facts above") { notes = draft.suggestedNotes }
                        .buttonStyle(.sjelLink)
                        .font(.caption)
                }
            }

            if let version = draft?.version, !version.isEmpty {
                Toggle("Reopen when \(version) changes", isOn: $pinVersion)
                    .help("Writes 'version \(version)' to the Revisit column. A scan of another version reopens the target.")
            }

            HStack {
                Toggle("Set revisit date", isOn: $useRevisitDate)
                if useRevisitDate {
                    DatePicker("", selection: $revisitDate, displayedComponents: .date)
                        .labelsHidden()
                }
            }

            if let error {
                StatusLabel(error, tint: .red).font(.callout)
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(saving ? "Saving…" : "Save to Security.md") {
                    save()
                }
                .buttonStyle(.glassProminent)
                .disabled(saving)
            }
        }
        .padding(20)
        .buttonStyle(.glass)
        .frame(width: 520)
        .task {
            let loaded = try? await SecurityRemediationRunner.verdictDraft(target: targetName)
            draft = loaded
            if existing == nil, notes.isEmpty, let loaded { notes = loaded.suggestedNotes }
        }
    }

    private func save() {
        saving = true
        error = nil
        let revisitStr: String
        if useRevisitDate {
            let comps = Calendar.current.dateComponents([.year, .month, .day], from: revisitDate)
            revisitStr = String(format: "%04d-%02d-%02d", comps.year ?? 2027, comps.month ?? 1, comps.day ?? 1)
        } else {
            revisitStr = ""
        }
        Task {
            do {
                let message = try await SecurityRemediationRunner.saveVerdict(
                    target: targetName,
                    verdict: verdict,
                    notes: notes,
                    revisit: revisitStr,
                    version: pinVersion ? draft?.version ?? "" : ""
                )
                onSaved(message)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}

struct SecurityRemediationHistorySheet: View {
    let onRolledBack: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var entries: [RemediationHistoryEntry] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Remediation History", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
            }

            if let error {
                StatusLabel(error, tint: .red).font(.callout)
            }

            if loading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 160)
            } else if entries.isEmpty {
                ContentUnavailableView(
                    "No remediations logged yet",
                    systemImage: "checkmark.shield",
                    description: Text("Applied fixes and rollbacks are recorded in ~/.local/state/sjel/security/remediation-log.jsonl.")
                )
                .frame(minHeight: 180)
            } else {
                List(entries) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.summary)
                                .font(.callout.weight(.medium))
                            Text("\(entry.action) · \(entry.timestamp ?? "")")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(SjelText.secondary)
                        }
                        Spacer()
                        if entry.reversible == true {
                            Button("Rollback") {
                                Task {
                                    do {
                                        let msg = try await SecurityRemediationRunner.rollback(id: entry.id)
                                        onRolledBack(msg)
                                        entries = (try? await SecurityRemediationRunner.loadHistory()) ?? entries
                                    } catch {
                                        self.error = error.localizedDescription
                                    }
                                }
                            }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                        }
                    }
                }
                .frame(minHeight: 220)
            }
        }
        .padding(20)
        .buttonStyle(.glass)
        .frame(width: 560, height: 380)
        .task {
            do {
                entries = try await SecurityRemediationRunner.loadHistory()
            } catch {
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}

struct AddRadarItemSheet: View {
    struct Prefill: Identifiable, Sendable {
        let id = UUID()
        var tool: String = ""
        var category: String = "CLI"
        var status: String = "watching"
        var replaces: String = ""
        var brew: String = ""
        var url: String = ""
        var notes: String = ""

        /// A link can propose a repository. Only the owner can save a verdict in the sheet.
        static func readingLink(_ link: URL, existing: () -> [ToolingRadarItem] = { AppInventoryScanner.loadToolingRadar() }) -> Self? {
            guard link.scheme == "sjel", link.host() == "radar", link.path().isEmpty,
                  let address = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value,
                  let match = address.wholeMatch(of: #/https://github\.com/([a-zA-Z0-9_-]+)/([a-zA-Z0-9_.-]+)/?/#),
                  ![".", ".."].contains(match.2) else { return nil }
            let repository = "\(match.1)/\(match.2)", url = "https://github.com/" + repository
            let rows = existing()
            if let row = rows.first(where: { $0.url.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) == url.lowercased() }) {
                return Self(tool: row.tool, category: row.category, status: row.status, replaces: row.replaces, brew: row.brew, url: row.url, notes: row.notes)
            }
            // Radar updates by tool name. Never replace another repository with the same short name.
            let tool = rows.contains { $0.id == match.2.lowercased() } ? repository : String(match.2)
            guard !rows.contains(where: { $0.id == tool.lowercased() }) else { return nil }
            return Self(tool: tool, url: url)
        }
    }

    let prefill: Prefill
    let onSaved: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var tool: String
    @State private var category: String
    @State private var status: String
    @State private var replaces: String
    @State private var brew: String
    @State private var url: String
    @State private var notes: String
    @State private var saving = false
    @State private var error: String?

    private static let statuses = ["watching", "trying", "adopted", "passed"]
    private static let categories = ["CLI", "App", "Library", "Editor", "Security", "AI"]

    init(prefill: Prefill = Prefill(), onSaved: @escaping (String) -> Void) {
        self.prefill = prefill
        self.onSaved = onSaved
        _tool = State(initialValue: prefill.tool)
        _category = State(initialValue: prefill.category)
        _status = State(initialValue: prefill.status)
        _replaces = State(initialValue: prefill.replaces)
        _brew = State(initialValue: prefill.brew)
        _url = State(initialValue: prefill.url)
        _notes = State(initialValue: prefill.notes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Add / Edit Tooling Radar", systemImage: "binoculars")
                .font(.headline)

            Form {
                TextField("Tool name", text: $tool)
                Picker("Category", selection: $category) {
                    ForEach(Self.categories, id: \.self) { Text($0).tag($0) }
                }
                Picker("Status", selection: $status) {
                    ForEach(Self.statuses, id: \.self) { Text($0.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
                TextField("Replaces (optional)", text: $replaces)
                TextField("Brew formula/cask (optional)", text: $brew)
                TextField("URL / GitHub repo (optional)", text: $url)
                TextField("Why watch / notes", text: $notes, axis: .vertical)
                    .lineLimit(2...4)
            }

            if let error {
                StatusLabel(error, tint: .red).font(.callout)
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(saving ? "Saving…" : "Save to Tooling-Radar.md") {
                    save()
                }
                .buttonStyle(.glassProminent)
                .disabled(saving || tool.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .buttonStyle(.glass)
        .frame(width: 480)
    }

    private func save() {
        saving = true
        error = nil
        Task {
            do {
                let msg = try await SecurityRemediationRunner.upsertRadarItem(
                    tool: tool,
                    category: category,
                    status: status,
                    replaces: replaces,
                    brew: brew,
                    url: url,
                    notes: notes
                )
                onSaved(msg)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}
