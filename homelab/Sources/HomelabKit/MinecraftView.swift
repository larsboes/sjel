import SjelKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Homelab → Minecraft: game night on the node, and the settings in `nodes.toml` through a pull request.
struct MinecraftView: View {
    @State var store: MinecraftStore
    @State private var newPlayer = ""
    /// Shown on tap only and held in this view alone. Never stored or logged.
    @State private var code: String?
    @State private var confirmStop = false
    @State private var confirmRotate = false

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.l) {
            liveCard
            if !store.checkedToken {
                NodeCardSurface {
                    ProgressView("Checking settings…")
                }
            } else if store.hasToken {
                settingsCard
                if store.pullRequest != nil || !store.changes.isEmpty { pullRequestCard }
            } else {
                TokenSetupCard(store: store)
            }
            if let error = store.settingsError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
            }
        }
        .task { await store.refresh() }
        .onDisappear { code = nil }
        .disabled(store.busy)
        .accessibilityIdentifier("sjel.homelab.minecraft")
    }

    // MARK: Live

    private var liveCard: some View {
        let running = store.live?.running == true
        return NodeCardSurface {
            HStack {
                Label("Game night", systemImage: "gamecontroller").font(.headline)
                Spacer()
                if store.busy { ProgressView().controlSize(.small) }
            }
            if let live = store.live {
                Text(running ? "Running" : "Stopped").font(.subheadline.weight(.medium))
                if running {
                    Text(live.players.isEmpty ? "No players online" : "Online: " + live.players.joined(separator: ", "))
                        .font(.callout)
                    HStack(spacing: 16) {
                        if let tps = live.tps { Text("TPS \(tps.formatted(.number.precision(.fractionLength(1))))") }
                        if let started = MinecraftLiveState.date(live.startedAt) {
                            Text("Started \(started, format: .relative(presentation: .named))")
                        }
                        if let stop = MinecraftLiveState.date(live.idleStopAt) {
                            Text("Idle stop \(stop, format: .relative(presentation: .named))")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    if running {
                        Button("Stop", systemImage: "stop.fill", role: .destructive) { confirmStop = true }
                        Button("Show invite code", systemImage: "ticket") {
                            Task { code = await store.inviteCode() }
                        }
                        Button("New code", systemImage: "arrow.triangle.2.circlepath") { confirmRotate = true }
                    } else {
                        Button("Start", systemImage: "play.fill") { Task { await store.start() } }
                    }
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refreshLive() } }
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
                if let code, running {
                    HStack {
                        Text(code).font(.body.monospaced()).textSelection(.enabled)
                        Spacer()
                        Button("Copy", systemImage: "doc.on.doc") { Self.copy(code) }
                        Button("Hide", systemImage: "eye.slash") { self.code = nil }.labelStyle(.iconOnly)
                    }
                    .padding(8)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
            } else if store.liveError == nil {
                ProgressView("Asking the node…")
            }
            if let error = store.liveError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
            }
        }
        .confirmationDialog("Stop the server?", isPresented: $confirmStop) {
            Button("Stop", role: .destructive) { Task { code = nil; await store.stop() } }
        } message: {
            Text(store.live?.players.isEmpty == false ? "Players online: \(store.live!.players.joined(separator: ", "))." : "No players online.")
        }
        .confirmationDialog("Replace the invite code?", isPresented: $confirmRotate) {
            Button("New code", role: .destructive) { Task { code = nil; await store.rotate() } }
        } message: {
            Text("The old code stops working. Players online reconnect with the new code. Use it when a code leaked.")
        }
    }

    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    // MARK: Settings

    @ViewBuilder private var settingsCard: some View {
        NodeCardSurface {
            Label("Settings in nodes.toml", systemImage: "doc.text").font(.headline)
            if let settings = store.settings {
                Text("Whitelist").font(.subheadline.weight(.medium))
                ForEach(settings.whitelist) { player in
                    HStack {
                        Text(player.name)
                        Text(player.uuid).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Remove \(player.name)", systemImage: "minus.circle", role: .destructive) { store.remove(player) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                    .font(.callout)
                }
                HStack {
                    TextField("Minecraft name", text: $newPlayer)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .onSubmit(addPlayer)
                    Button("Add", systemImage: "plus", action: addPlayer)
                        .disabled(!MinecraftPlayer.isValidName(newPlayer.trimmingCharacters(in: .whitespaces)))
                }
                Text("Add opens a pull request. If the server runs, the player can join at once.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                ForEach(MinecraftSettings.Key.allCases, id: \.self) { key in
                    if let value = settings.numbers[key] {
                        Stepper("\(key.title): \(value)", value: Binding(get: { value }, set: { store.set(key, $0) }), in: key.range)
                    }
                }
                if let difficulty = settings.difficulty {
                    Picker("Difficulty", selection: Binding(get: { difficulty }, set: { store.setDifficulty($0) })) {
                        ForEach(MinecraftSettings.difficulties, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                }
                if !settings.mods.isEmpty {
                    Text("Mods (clients need the same set): " + settings.mods.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let vm = settings.vmEnabled {
                    Text(vm ? "Runs in the game VM." : "Runs on the host, not in the game VM.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if store.settingsError == nil {
                ProgressView("Reading nodes.toml…")
            }
        }
    }

    private func addPlayer() {
        let name = newPlayer.trimmingCharacters(in: .whitespaces)
        guard MinecraftPlayer.isValidName(name) else { return }
        Task {
            await store.add(playerNamed: name)
            if store.settingsError == nil { newPlayer = "" }
        }
    }

    // MARK: Pull request

    private var pullRequestCard: some View {
        NodeCardSurface {
            Label(store.pullRequest.map { "Pull request #\($0.number)" } ?? "Unsent changes", systemImage: "arrow.triangle.pull")
                .font(.headline)
            ForEach(store.changes, id: \.self) { Text("• \($0)").font(.callout) }
            if !store.changes.isEmpty {
                HStack {
                    Button(store.pullRequest == nil ? "Open pull request" : "Add to pull request", systemImage: "paperplane") {
                        Task { await store.submit() }
                    }
                    .buttonStyle(ReadableProminentButtonStyle())
                    Button("Discard", role: .destructive) { store.discardChanges() }
                }
            }
            if let pull = store.pullRequest {
                HStack {
                    Text(ciText).font(.callout).foregroundStyle(ciTint)
                    Spacer()
                    Link("Open on GitHub", destination: pull.htmlUrl).font(.callout)
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await store.refreshPullRequest() } }
                        .labelStyle(.iconOnly)
                }
                if store.ci == .passed && store.changes.isEmpty {
                    Button("Merge", systemImage: "arrow.triangle.merge") { Task { await store.merge() } }
                        .buttonStyle(ReadableProminentButtonStyle())
                        .disabled(pull.mergeable == false)
                    Text("The node's auto-deploy applies it after the merge.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var ciText: String {
        switch store.ci {
        case .passed: "Checks passed"
        case .failed(let names): "Checks failed: " + names.joined(separator: ", ")
        case .pending, nil: "Checks running…"
        }
    }

    private var ciTint: Color {
        switch store.ci {
        case .passed: .green
        case .failed: .red
        case .pending, nil: .orange
        }
    }
}

private struct TokenSetupCard: View {
    let store: MinecraftStore
    @State private var token = ""
    @State private var saveError: String?

    var body: some View {
        NodeCardSurface {
            Label("GitHub token needed", systemImage: "key").font(.headline)
            Text("""
            Settings change through pull requests on \(store.repository ?? "the homelab repository"). Create a fine-grained \
            token for that repository only, with Contents and Pull requests read and write, and \
            Actions read only.
            """)
            .font(.callout)
            Text("On the Mac, store it with this command. It asks for the token:").font(.caption)
            Text(GitHubToken.setupCommand).font(.caption.monospaced()).textSelection(.enabled)
            HStack {
                SecureField("Or paste the token here", text: $token).textFieldStyle(.roundedBorder)
                Button("Save") {
                    do {
                        try GitHubToken.save(token)
                        token = ""
                        Task { await store.loadSettings() }
                    } catch {
                        saveError = MinecraftStore.describe(error)
                    }
                }
                .disabled(token.isEmpty)
            }
            if let saveError { Text(saveError).font(.caption).foregroundStyle(.orange) }
            Text("Keychain item: service \(GitHubToken.service), account \(GitHubToken.account).")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// iOS keeps a prominent label white, which is unreadable on a light accent in dark mode. The Mac adapts it.
private struct ReadableProminentButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Prominent(configuration: configuration) }

    private struct Prominent: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration

        var body: some View {
            Button(role: configuration.role, action: configuration.trigger) {
                #if os(iOS)
                if isEnabled {
                    configuration.label.foregroundStyle(Color(uiColor: .systemBackground))
                } else {
                    configuration.label
                }
                #else
                configuration.label
                #endif
            }
            .buttonStyle(.borderedProminent)
        }
    }
}
