import AppKit
import SjelKit
import SwiftUI

/// One agent's wiring, as `agents/check-setup --json` reports it.
struct AgentStatus: Decodable, Identifiable, Hashable {
    struct Prompt: Decodable, Hashable {
        let path: String
        let state: String
    }

    let agent: String
    let ok: Bool
    let problems: [String]
    let prompt: Prompt
    let skills: [String]

    var id: String { agent }
    var promptNeedsApply: Bool { prompt.state != "ok" }

    var displayName: String {
        switch agent {
        case "claude": "Claude Code"
        case "pi": "Pi"
        case "agy": "Antigravity"
        case "codex": "Codex"
        default: agent
        }
    }
}

/// profile.md as agent-config's `prompt/prompt profile --json` reports it. The script owns the review rule.
struct ProfileReview: Decodable, Equatable {
    let path: String
    let text: String
    let reviewed: String?
    let days: Int?
    let reviewDays: Int
    let due: Bool

    enum CodingKeys: String, CodingKey {
        case path, text, reviewed, days, due
        case reviewDays = "review_days"
    }
}

/// Runs the Sjel agent scripts. The scripts own every rule; this type only calls them.
@MainActor @Observable
final class AgentSetup {
    private(set) var agents: [AgentStatus] = []
    private(set) var diffs: [String: String] = [:]
    private(set) var isRunning = false
    private(set) var message: String?
    private(set) var profile: ProfileReview?
    var profileDraft = ""

    private static let agentsDir = SjelPaths.privateRoot.appending(path: "agents", directoryHint: .isDirectory)
    /// The public agent tools, checked out next to Sjel. The private overlay is in `sjel-private`.
    private static let promptTool = SjelPaths.repoRoot.deletingLastPathComponent()
        .appending(path: "agent-config/prompt/prompt")
    static let promptSource = agentsDir.appending(path: "overlay/prompt", directoryHint: .isDirectory)
    static let proposals = SjelPaths.privateRoot.appending(path: "docs/Workstreams/Agent prompt.md")

    /// A Finder or Dock launch gets a minimal PATH; the checks look up the agent CLIs on it.
    private static let environment: [String: String] = {
        let home = URL.homeDirectory.path
        let path = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        return ["PATH": path.joined(separator: ":"), "HOME": home]
    }()

    var needsApply: [AgentStatus] { agents.filter(\.promptNeedsApply) }
    var profileChanged: Bool { profile.map { $0.text != profileDraft } ?? false }
    var attention: [AgentStatus] { agents.filter { !$0.ok } }

    func refresh() async {
        isRunning = true
        defer { isRunning = false }
        do {
            let output = try await Self.run(Self.agentsDir.appending(path: "check-setup"), ["--json"])
            agents = try JSONDecoder().decode([AgentStatus].self, from: output.stdout)
            diffs = [:]
            for agent in agents where agent.promptNeedsApply {
                diffs[agent.agent] = try await Self.run(Self.promptTool, ["diff", agent.agent]).stdoutText
            }
            message = nil
        } catch {
            message = "The agent check did not run: \(error.localizedDescription)"
        }
    }

    func applyPrompt() async {
        let names = needsApply.map(\.agent)
        guard !names.isEmpty else { return }
        isRunning = true
        do {
            let output = try await Self.run(Self.promptTool, ["apply"] + names)
            if output.exitCode != 0 {
                message = output.stderrText.isEmpty ? "Apply failed." : output.stderrText
            }
        } catch {
            message = "Apply did not run: \(error.localizedDescription)"
        }
        isRunning = false
        await refresh()
    }

    func loadProfile() async {
        await runProfile([])
    }

    /// Writes the draft to profile.md, or only renews the review date when nothing changed.
    func saveProfile() async {
        isRunning = true
        let file = FileManager.default.temporaryDirectory.appending(path: "sjel-profile-\(UUID()).md")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try profileDraft.write(to: file, atomically: true, encoding: .utf8)
            await runProfile(["--save", file.path])
        } catch {
            message = "The profile was not saved: \(error.localizedDescription)"
        }
        isRunning = false
        await refresh()
    }

    /// Copies the custom instructions for web chat assistants (`prompt web`).
    func copyWebInstructions() async -> Bool {
        do {
            let output = try await Self.run(Self.promptTool, ["web"])
            guard output.exitCode == 0 else {
                message = output.stderrText.isEmpty ? "prompt web failed." : output.stderrText
                return false
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(output.stdoutText, forType: .string)
            return true
        } catch {
            message = "prompt web did not run: \(error.localizedDescription)"
            return false
        }
    }

    private func runProfile(_ arguments: [String]) async {
        do {
            let output = try await Self.run(Self.promptTool, ["profile", "--json"] + arguments)
            let review = try JSONDecoder().decode(ProfileReview.self, from: output.stdout)
            if arguments.isEmpty && profileChanged { return }
            profile = review
            profileDraft = review.text
        } catch {
            message = "The profile did not load: \(error.localizedDescription)"
        }
    }

    private static func run(_ url: URL, _ arguments: [String]) async throws -> Subprocess.Output {
        try await Subprocess.python([url.path] + arguments, environment: environment)
    }
}

struct AgentsView: View {
    private static let sharedSetup = AgentSetup()
    @MainActor private static var loadState = CachedLoadState()
    @State private var setup = sharedSetup
    @State private var loadState = Self.loadState
    @State private var openDiff: String?
    @State private var copiedWeb = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summary
                if let message = setup.message {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                if !setup.attention.isEmpty {
                    attentionCard
                }
                profileCard
                SkillMatrix(agents: setup.agents)
            }
            .padding(SjelSpacing.xl)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .task {
            guard !setup.isRunning else { return }
            await setup.refresh()
            if !setup.profileChanged { await setup.loadProfile() }
            loadState.markLoaded()
            Self.loadState = loadState
        }
        .toolbar {
            ToolbarItem {
                Button {
                    Task {
                        await setup.refresh()
                        loadState.markLoaded()
                        Self.loadState = loadState
                    }
                } label: {
                    Label("Check Again", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(setup.isRunning)
                .help(loadState.refreshHelp("Run agents/check-setup again"))
            }
        }
    }

    private var summary: some View {
        SjelCard {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: setup.attention.isEmpty ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(setup.attention.isEmpty ? .green : .orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.headline)
                    Text("One prompt source for every agent. Edit it, then apply.")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                }
                Spacer()
                if setup.isRunning {
                    ProgressView().controlSize(.small)
                }
                Menu {
                    Button("Open Prompt Source") { NSWorkspace.shared.open(AgentSetup.promptSource) }
                    Button("Open Proposals") { NSWorkspace.shared.open(AgentSetup.proposals) }
                } label: {
                    Label("Edit", systemImage: "square.and.pencil")
                }
                .fixedSize()
                if !setup.needsApply.isEmpty {
                    Button(applyLabel) { Task { await setup.applyPrompt() } }
                        .buttonStyle(.glassProminent)
                        .disabled(setup.isRunning)
                        .accessibilityIdentifier("sjel.agents.apply")
                }
            }
        }
    }

    private var profileCard: some View {
        let highlightSave = (setup.profileChanged || setup.profile?.due == true) && setup.needsApply.isEmpty
        return SjelCard(spacing: SjelSpacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("About Me").font(.headline)
                if let profile = setup.profile {
                    Label(reviewText(profile), systemImage: profile.due ? "clock.badge.exclamationmark" : "checkmark")
                        .font(.callout)
                        .foregroundStyle(profile.due ? .orange : .secondary)
                }
                Spacer()
                Button(copiedWeb ? "Copied" : "Copy Web Instructions") {
                    Task {
                        copiedWeb = await setup.copyWebInstructions()
                        try? await Task.sleep(for: .seconds(2))
                        copiedWeb = false
                    }
                }
                .help("Copy your profile and answer rules for the custom instructions of Gemini, claude.ai and ChatGPT")
                if highlightSave {
                    Button(setup.profileChanged ? "Save" : "Mark Reviewed") {
                        Task { await setup.saveProfile() }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(setup.isRunning || setup.profile == nil)
                    .accessibilityIdentifier("sjel.agents.profile.save")
                } else {
                    Button(setup.profileChanged ? "Save" : "Mark Reviewed") {
                        Task { await setup.saveProfile() }
                    }
                    .buttonStyle(.glass)
                    .disabled(setup.isRunning || setup.profile == nil)
                    .accessibilityIdentifier("sjel.agents.profile.save")
                }
            }
            Text("What every agent and web assistant knows about you. Saving marks it reviewed; then apply the prompt.")
                .font(.callout)
                .foregroundStyle(SjelText.secondary)
            TextEditor(text: $setup.profileDraft)
                .font(.body.monospaced())
                .frame(minHeight: 240)
                .accessibilityIdentifier("sjel.agents.profile.editor")
        }
    }

    private func reviewText(_ profile: ProfileReview) -> String {
        guard let reviewed = profile.reviewed, let days = profile.days else { return "Never reviewed" }
        let age = days == 0 ? "today" : "\(days) days ago"
        return profile.due ? "Reviewed \(reviewed), \(age). Review due" : "Reviewed \(age)"
    }

    private var headline: String {
        if setup.agents.isEmpty { return setup.isRunning ? "Checking agents…" : "No agent data" }
        let count = setup.attention.count
        return count == 0 ? "All \(setup.agents.count) agents in sync" : "\(count) of \(setup.agents.count) agents need attention"
    }

    private var applyLabel: String {
        "Apply Prompt to " + ListFormatter.localizedString(byJoining: setup.needsApply.map(\.displayName))
    }

    private var attentionCard: some View {
        SjelCard {
            Label { Text("Needs attention") } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                .font(.headline)
            ForEach(setup.attention) { agent in
                VStack(alignment: .leading, spacing: 4) {
                    Text(agent.displayName).font(.subheadline.weight(.semibold))
                    ForEach(agent.problems, id: \.self) { problem in
                        Label(problem, systemImage: "xmark.circle")
                            .font(.callout)
                            .foregroundStyle(SjelText.secondary)
                            .textSelection(.enabled)
                    }
                    if let diff = setup.diffs[agent.agent], !diff.isEmpty {
                        DisclosureGroup("What Apply changes", isExpanded: Binding(
                            get: { openDiff == agent.agent },
                            set: { openDiff = $0 ? agent.agent : nil }
                        )) {
                            ScrollView([.vertical, .horizontal]) {
                                Text(diff)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 260)
                        }
                        .font(.callout)
                    }
                }
            }
        }
    }
}

/// Skills per agent. Skills that only some agents load come first.
private struct SkillMatrix: View {
    let agents: [AgentStatus]

    private var rows: [(name: String, partial: Bool)] {
        let all = Set(agents.flatMap(\.skills))
        return all.map { name in
            (name, !agents.allSatisfy { $0.skills.contains(name) })
        }
        .sorted { ($0.partial ? 0 : 1, $0.name) < ($1.partial ? 0 : 1, $1.name) }
    }

    var body: some View {
        SjelCard {
            Text("Skills").font(.headline)
            if agents.isEmpty {
                Text("No data yet.").foregroundStyle(SjelText.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Skill").font(.caption.weight(.semibold))
                        ForEach(agents) { agent in
                            Text(agent.displayName).font(.caption.weight(.semibold))
                                .gridColumnAlignment(.center)
                        }
                    }
                    Divider()
                    ForEach(rows, id: \.name) { row in
                        GridRow {
                            Text(row.name)
                                .font(.callout.monospaced())
                                .foregroundStyle(row.partial ? .primary : .secondary)
                            ForEach(agents) { agent in
                                let has = agent.skills.contains(row.name)
                                Image(systemName: has ? "checkmark" : "minus")
                                    .foregroundStyle(has ? Color.green : Color.secondary)
                                    .accessibilityLabel(has ? "\(agent.displayName) loads \(row.name)"
                                                            : "\(agent.displayName) does not load \(row.name)")
                            }
                        }
                    }
                }
                Text("Built-in skills of each agent are not listed. The writing skills load from the prompt, not from a skill folder.")
                    .font(.callout)
                    .foregroundStyle(SjelText.secondary)
                    .padding(.top, 2)
            }
        }
    }
}
