import SjelKit
import SoundscapeKit
import SwiftUI

struct PaletteAction: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    var category: String = "Actions"
    var shortcut: String? = nil
    let perform: () -> Void
}

struct CommandPaletteView: View {
    let actions: [PaletteAction]
    @Binding var isPresented: Bool
    let share: (URL) -> Void

    @AppStorage("sjel.palette.recentIDs") private var recentIDsRaw = ""
    @State private var query = ""
    @State private var selectedID: String?
    @FocusState private var searchFocused: Bool
    @State private var askMode = false
    @State private var isLoadingAnswer = false
    @State private var assistantAnswer = ""
    @State private var assistantSources: [String] = []
    @State private var lastAskedQuery = ""
    @State private var askTask: Task<Void, Never>?

    private static let askRowID = "__sjel_ask_on_device__"

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showsAskRow: Bool {
        !trimmedQuery.isEmpty && (askMode || MacOnDeviceIntelligence.looksLikeQuestion(trimmedQuery) || filtered.isEmpty)
    }

    private var showingAnswerPane: Bool {
        askMode || isLoadingAnswer || !assistantAnswer.isEmpty
    }

    private var recentIDs: [String] {
        recentIDsRaw.split(separator: ",").map(String.init)
    }

    private var recentActions: [PaletteAction] {
        let byID = Dictionary(uniqueKeysWithValues: actions.map { ($0.id, $0) })
        return recentIDs.compactMap { byID[$0] }
    }

    private var capturePayload: String? {
        let lower = trimmedQuery.lowercased()
        for prefix in ["capture ", "inbox ", "+ "] {
            if lower.hasPrefix(prefix) {
                let text = String(trimmedQuery.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
        }
        return nil
    }

    private var filtered: [PaletteAction] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return actions }
        var results = actions
            .compactMap { action -> (action: PaletteAction, score: Int)? in
                let score = Self.fuzzyScore(query: trimmed, title: action.title, subtitle: action.subtitle)
                return score > 0 ? (action, score) : nil
            }
            .sorted { $0.score > $1.score }
            .map(\.action)
        if let link = Self.readingLink(trimmed) {
            results.insert(PaletteAction(id: "reading.save", title: "Save to Reading…", subtitle: trimmed, systemImage: SjelWebArea.reading.symbol, category: "Capture") { share(link) }, at: 0)
        } else if let text = capturePayload {
            let (said, words) = PlanCapture.said(text)
            let kinds = [said ?? .task] + PlanCapture.Kind.allCases.filter { $0 != said ?? .task }
            results = kinds.map { kind in
                PaletteAction(id: "__sjel_capture_\(kind.rawValue)__", title: "Save as \(kind.title)", subtitle: "“\(words)”", systemImage: kind.symbol, category: "Capture") {
                    MacPlan.capture(words, as: kind)
                }
            } + results
        }
        return results
    }

    static func readingLink(_ text: String) -> URL? {
        guard !text.contains(where: \.isWhitespace), let link = URL(string: text), SharedItem.canRead(link) else { return nil }
        return link
    }

    private var grouped: [(category: String, items: [PaletteAction])] {
        var order: [String] = []
        var map: [String: [PaletteAction]] = [:]
        let recents = recentActions
        let recentSet = Set(recents.map(\.id))
        if !recents.isEmpty {
            order.append("Recent")
            map["Recent"] = recents
        }
        for item in filtered where !recentSet.contains(item.id) {
            if map[item.category] == nil { order.append(item.category) }
            map[item.category, default: []].append(item)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: askMode ? "sparkles" : "magnifyingglass")
                    .foregroundStyle(askMode ? Color.accentColor : .secondary)
                TextField(
                    askMode
                        ? "Ask Sjel on-device (security, projects, trips)…"
                        : "Find a tool, paste a link, type + new task, or ask Sjel…",
                    text: $query
                )
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($searchFocused)
                .onSubmit { runSelected() }

                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        askMode.toggle()
                    }
                    if askMode {
                        selectedID = Self.askRowID
                        if !trimmedQuery.isEmpty && assistantAnswer.isEmpty {
                            runAskOnDevice()
                        }
                    } else {
                        clearAssistantState()
                        selectedID = filtered.first?.id
                    }
                } label: {
                    Label("Ask", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(askMode ? Color.accentColor : .secondary)
                .controlSize(.small)
                .help("Ask about Needs You, local projects or upcoming trips")

                Button("Esc") { isPresented = false }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(SjelSpacing.l)

            Divider()

            if showingAnswerPane {
                askAnswerPane
                    .frame(height: 320)
            } else if filtered.isEmpty && !showsAskRow {
                ContentUnavailableView.search(text: query)
                    .frame(height: 320)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $selectedID) {
                        if showsAskRow {
                            Section("On-Device Assistant") {
                                askActionRow
                            }
                        }
                        if trimmedQuery.isEmpty {
                            ForEach(grouped, id: \.category) { group in
                                Section(group.category) {
                                    ForEach(group.items) { action in
                                        actionRow(action)
                                    }
                                }
                            }
                        } else if !filtered.isEmpty {
                            Section(showsAskRow ? "Actions" : "") {
                                ForEach(filtered) { action in
                                    actionRow(action)
                                }
                            }
                        }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .frame(height: 320)
                    .onChange(of: selectedID) { _, newID in
                        if let newID {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 540)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
        .shadow(radius: 24, y: 10)
        .onAppear {
            selectedID = visibleActionIDs.first
            searchFocused = true
        }
        .onDisappear {
            askTask?.cancel()
            askTask = nil
        }
        .onChange(of: query) { _, _ in
            if !askMode {
                clearAssistantState()
                selectedID = showsAskRow && filtered.isEmpty ? Self.askRowID : visibleActionIDs.first
            }
        }
        .onKeyPress(.downArrow) {
            moveSelection(delta: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(delta: -1)
            return .handled
        }
    }

    private var askActionRow: some View {
        Button {
            runAskOnDevice()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .frame(width: 22)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ask Sjel (On-Device): \"\(trimmedQuery)\"")
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Text("Needs You, local projects and upcoming trips")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Text("↩︎")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: SjelRadius.chip))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tag(Self.askRowID)
        .id(Self.askRowID)
    }

    private var askAnswerPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label(
                    "Ask Sjel · Local Read-Only",
                    systemImage: "sparkles"
                )
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                if isLoadingAnswer {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer()
                Button("Back to Actions") {
                    withAnimation(.easeOut(duration: 0.14)) {
                        askMode = false
                        clearAssistantState()
                        selectedID = filtered.first?.id
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            if !lastAskedQuery.isEmpty {
                Text(lastAskedQuery)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            ScrollView {
                if assistantAnswer.isEmpty && !isLoadingAnswer {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Try asking about your local workspace — zero network calls:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 6) {
                            quickAskChip("Security digest status?")
                            quickAskChip("What is my next trip?")
                            quickAskChip("Projects with security updates?")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                } else {
                    Text(assistantAnswer.isEmpty ? "Reading local data…" : assistantAnswer)
                        .font(.body)
                        .foregroundStyle(assistantAnswer.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(SjelSpacing.m)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                }
            }

            if !assistantSources.isEmpty {
                HStack(spacing: 6) {
                    Text("Sources:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(assistantSources, id: \.self) { source in
                        Text(source)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
        .padding(SjelSpacing.l)
    }

    private func quickAskChip(_ sample: String) -> some View {
        Button(sample) {
            query = sample
            runAskOnDevice()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func actionRow(_ action: PaletteAction) -> some View {
        Button {
            execute(action)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: action.systemImage)
                    .frame(width: 22)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.title)
                        .font(.body.weight(.medium))
                    Text(action.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let shortcut = action.shortcut {
                    Text(shortcut)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: SjelRadius.chip))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tag(action.id)
        .id(action.id)
    }

    private var visibleActionIDs: [String] {
        trimmedQuery.isEmpty ? grouped.flatMap(\.items).map(\.id) : filtered.map(\.id)
    }

    private func moveSelection(delta: Int) {
        guard !showingAnswerPane else { return }
        var orderedIDs = visibleActionIDs
        if showsAskRow {
            orderedIDs.insert(Self.askRowID, at: 0)
        }
        guard !orderedIDs.isEmpty else { return }
        let idx = orderedIDs.firstIndex { $0 == selectedID } ?? 0
        let next = min(max(0, idx + delta), orderedIDs.count - 1)
        selectedID = orderedIDs[next]
    }

    private func runSelected() {
        if askMode || selectedID == Self.askRowID || (filtered.isEmpty && showsAskRow) {
            runAskOnDevice()
            return
        }
        let target = filtered.first { $0.id == selectedID } ?? filtered.first
        guard let target else { return }
        execute(target)
    }

    private func runAskOnDevice() {
        let prompt = trimmedQuery
        guard !prompt.isEmpty else { return }
        askTask?.cancel()
        askMode = true
        lastAskedQuery = prompt
        assistantAnswer = ""
        assistantSources = []
        isLoadingAnswer = true
        askTask = Task {
            let reply = await MacOnDeviceIntelligence.assistantReply(for: prompt)
            guard !Task.isCancelled else { return }
            assistantAnswer = reply.text
            assistantSources = reply.sources
            isLoadingAnswer = false
        }
    }

    private func clearAssistantState() {
        askTask?.cancel()
        askTask = nil
        isLoadingAnswer = false
        assistantAnswer = ""
        assistantSources = []
        lastAskedQuery = ""
    }

    private func execute(_ action: PaletteAction) {
        var updated = recentIDs.filter { $0 != action.id }
        updated.insert(action.id, at: 0)
        recentIDsRaw = updated.prefix(5).joined(separator: ",")
        isPresented = false
        action.perform()
    }

    /// Lightweight fuzzy subsequence scorer: prefix > substring > word-boundary subsequence > subsequence.
    static func fuzzyScore(query: String, title: String, subtitle: String) -> Int {
        let q = query.lowercased()
        let t = title.lowercased()
        let s = subtitle.lowercased()
        if t.hasPrefix(q) { return 1000 - t.count }
        if t.contains(q) { return 800 - t.count }
        if s.contains(q) { return 500 - s.count }
        let titleSub = subsequenceScore(query: q, target: t)
        if titleSub > 0 { return 300 + titleSub }
        let subSub = subsequenceScore(query: q, target: s)
        return subSub > 0 ? 100 + subSub : 0
    }

    private static func subsequenceScore(query: String, target: String) -> Int {
        let qChars = Array(query)
        let tChars = Array(target)
        var qi = 0
        var score = 0
        var prevMatch = -2
        for (ti, tc) in tChars.enumerated() where qi < qChars.count {
            if tc == qChars[qi] {
                score += 10
                if ti == prevMatch + 1 { score += 15 } // consecutive bonus
                if ti == 0 || tChars[ti - 1] == " " || tChars[ti - 1] == ":" { score += 20 } // word start bonus
                prevMatch = ti
                qi += 1
            }
        }
        return qi == qChars.count ? score : 0
    }
}
