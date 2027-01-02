import LearningKit
import PhotoReviewKit
import SoundscapeKit
import SoundscapeUI
import SwiftUI
import Translation
import SjelKit

/// The menu bar popover: **Now** (sound, headphones, commute), **Learn** and **Tools**.
struct MenuBarControlCenter: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case now = "Now"
        case learn = "Learn"
        /// The stored value keeps the earlier name of the tab.
        case tools = "Workspace"
        var id: String { rawValue }
        var title: String { self == .tools ? "Tools" : rawValue }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var soundscape: SoundscapePlayer
    @Bindable var sleep: SleepCycleController
    @Bindable var sony: SonyHeadphonesController
    @Bindable var updater: AppUpdateChecker
    @Bindable var learning: MacLearningStore
    let onOpenPopout: () -> Void
    let onOpenTool: (SjelTool) -> Void
    let onOpenSecurity: () -> Void
    let onOpenWorkspace: () -> Void
    let onSyncHealth: () -> Void
    var securityAlertCount: Int = 0
    var securityDriftCount: Int = 0
    @AppStorage("smiverk.menuBarTab") private var tab: Tab = .now
    @AppStorage("smiverk.menuBarForceDark") private var forceDark = false
    @State private var learnFilter: LearningCardFilter = .all
    @State private var learnIndex: Int = 0
    @State private var isVocabRevealed = false
    @State private var showingAddForm = false
    @State private var showingTranslation = false
    @State private var generatingExample = false
    @State private var showingDeveloperBuilds = false
    @State private var newKind: MacLearningCard.Kind = .vocab
    @State private var newTitle = ""
    @State private var newSnippet = ""
    @State private var newExample = ""
    @State private var newTag = ""
    @State private var commuteSnapshot: CommuteSnapshot?
    @State private var commuteRefreshing = false
    @State private var photoResumeSummary: String?
    @FocusState private var addFormFocused: Bool

    var body: some View {
        VStack(spacing: SjelSpacing.m) {
            HStack(spacing: SjelSpacing.s) {
                Picker("Section", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()

                Spacer()

                Button("Pop Out Soundscape", systemImage: "macwindow.on.rectangle", action: onOpenPopout)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Pop Out Soundscape")
                settingsMenu
            }

            if updater.updateAvailable || updater.isUpdating || updater.lastError != nil {
                updateBanner
            }

            if tab == .now {
                soundscapeCard
                if sony.hasConnectedSony {
                    sonyCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if let commuteSnapshot {
                    commuteCard(commuteSnapshot)
                }
            } else if tab == .learn {
                learnCardSection
            } else {
                if let photoResumeSummary {
                    photoResumeCard(photoResumeSummary)
                }
                toolsCard
                systemCard
            }

            footer
        }
        .padding(SjelSpacing.m)
        .frame(width: 356)
        .background(SjelSurface.canvas)
        .background {
            Group {
                Button("") { tab = .now }.keyboardShortcut("1", modifiers: .command)
                Button("") { tab = .learn }.keyboardShortcut("2", modifiers: .command)
                Button("") { tab = .tools }.keyboardShortcut("3", modifiers: .command)
            }
            .disabled(showingAddForm)
            .labelsHidden()
            .opacity(0)
            .allowsHitTesting(false)
        }
        .preferredColorScheme(forceDark ? .dark : nil)
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84), value: tab)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: soundscape.mode)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: sony.ancMode)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: sony.isRFCOMMConnected)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: sony.hasConnectedSony)
        .task(id: tab) {
            switch tab {
            case .now:
                sony.refreshDevices()
                let saved = await Task.detached(priority: .utility) { CommuteSnapshot.load() }.value
                if !Task.isCancelled { commuteSnapshot = saved }
            case .learn:
                learning.sync()
            case .tools:
                let summary = await Task.detached(priority: .utility) { Self.loadPhotoResumeSummary() }.value
                if !Task.isCancelled { photoResumeSummary = summary }
            }
        }
        .onKeyPress(.space) {
            guard !showingAddForm else { return .ignored }
            if tab == .now {
                soundscape.togglePlayPause()
                return .handled
            }
            guard tab == .learn, currentLearnCard.kind == .vocab else { return .ignored }
            toggleMeaning()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard tab == .learn, !showingAddForm else { return .ignored }
            stepLearnCard(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard tab == .learn, !showingAddForm else { return .ignored }
            stepLearnCard(1)
            return .handled
        }
    }

    private var settingsMenu: some View {
        Menu("Settings, Updates and Quit", systemImage: "slider.horizontal.3") {
            Button("Settings…", systemImage: "gearshape") { onOpenTool(.systemPermissions) }
            Button("Check Updates & Sync Health", systemImage: "arrow.triangle.2.circlepath") {
                updater.checkForUpdates(force: true)
                onSyncHealth()
            }
            Divider()
            Toggle("Always Dark Popover", isOn: $forceDark)
            Divider()
            Button("Quit \(sjelDisplayName)", systemImage: "power", role: .destructive) { NSApp.terminate(nil) }
        }
        .labelStyle(.iconOnly)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Settings, Updates & Quit")
    }

    private var footer: some View {
        HStack(spacing: SjelSpacing.s) {
            Button("Open \(sjelDisplayName)", action: onOpenWorkspace)
                .buttonStyle(.glass)
            Spacer()
            if let needsYouText {
                Button(action: onOpenSecurity) {
                    Label { Text(needsYouText) } icon: { Image(systemName: "shield.lefthalf.filled").foregroundStyle(.orange) }
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Needs You: \(sjelCount(securityAlertCount, "item")), \(sjelCount(securityDriftCount, "change")) since the last scan")
                .help("Open Needs You · \(sjelCount(securityDriftCount, "change")) since the last scan")
            }
        }
    }

    private var needsYouText: String? {
        if securityAlertCount > 0 { return "\(securityAlertCount) need\(securityAlertCount == 1 ? "s" : "") you" }
        return securityDriftCount > 0 ? sjelCount(securityDriftCount, "change") : nil
    }

    private var filteredLearningCards: [MacLearningCard] {
        learnFilter.filter(learning.cards, favorites: learning.favoriteIDs)
    }

    private var canSaveNewCard: Bool {
        let snippetOK = !newSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if newKind == .vocab {
            let titleOK = !newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return titleOK && snippetOK
        }
        return snippetOK
    }

    private var safeLearnIndex: Int {
        let count = max(1, filteredLearningCards.count)
        return ((learnIndex % count) + count) % count
    }

    private var currentLearnCard: MacLearningCard {
        let list = filteredLearningCards
        return list.isEmpty ? learning.currentCard : list[safeLearnIndex]
    }

    private var learnCardSection: some View {
        let card = currentLearnCard

        return VStack(alignment: .leading, spacing: SjelSpacing.m) {
            HStack(spacing: SjelSpacing.s) {
                ScrollView(.horizontal) {
                    GlassEffectContainer(spacing: 0) {
                        HStack(spacing: SjelSpacing.xs) {
                            ForEach(LearningCardFilter.allCases) { choice in
                                SjelChip(choice.shortTitle, count: choice == .all ? "\(learning.cards.count)" : nil, size: .compact,
                                         isSelected: learnFilter == choice) { showCards(choice) }
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
                Button(showingAddForm ? "Close Form" : "Add Card", systemImage: showingAddForm ? "xmark" : "plus") {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.25)) { showingAddForm.toggle() }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .help(showingAddForm ? "Close the form" : "Add a card")
            }

            if showingAddForm {
                SjelCard(spacing: SjelSpacing.s, padding: SjelSpacing.m) {
                    Picker("Kind", selection: $newKind) {
                        Text("Vocab").tag(MacLearningCard.Kind.vocab)
                        Text("Affirm").tag(MacLearningCard.Kind.affirmation)
                        Text("Quote").tag(MacLearningCard.Kind.quote)
                    }
                    .pickerStyle(.segmented)
                    .controlSize(.small)

                    if newKind == .vocab {
                        HStack(spacing: 6) {
                            TextField("Word or phrase", text: $newTitle)
                                .textFieldStyle(.roundedBorder)
                                .font(.footnote)
                                .focused($addFormFocused)
                            Button {
                                showingTranslation = true
                            } label: {
                                Image(systemName: "translate")
                                    .font(.footnote)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                            .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .help("Translate word using Apple Translation")

                            if MacOnDeviceIntelligence.isAvailable {
                                Button {
                                    let word = newTitle
                                    let def = newSnippet
                                    generatingExample = true
                                    Task {
                                        defer { generatingExample = false }
                                        if let sentence = await MacOnDeviceIntelligence.suggestVocabExample(word: word, definition: def) {
                                            newExample = sentence
                                        }
                                    }
                                } label: {
                                    Image(systemName: "sparkles")
                                        .font(.footnote)
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)
                                .disabled(generatingExample || newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                .help("Generate an example sentence on-device")
                            }
                        }
                        .translationPresentation(isPresented: $showingTranslation, text: newTitle) { translated in
                            if newSnippet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                newSnippet = translated
                            }
                        }
                        TextField("Meaning", text: $newSnippet)
                            .textFieldStyle(.roundedBorder)
                            .font(.footnote)
                        HStack(spacing: 6) {
                            TextField("Example (optional)", text: $newExample)
                                .textFieldStyle(.roundedBorder)
                                .font(.footnote)
                            TextField("Tag", text: $newTag)
                                .textFieldStyle(.roundedBorder)
                                .font(.footnote)
                                .frame(width: 76)
                        }
                    } else {
                        TextField(newKind == .quote ? "Quote…" : "Affirmation…", text: $newSnippet)
                            .textFieldStyle(.roundedBorder)
                            .font(.footnote)
                            .focused($addFormFocused)
                        TextField(newKind == .quote ? "Attribution (optional)" : "Title (optional)", text: $newTitle)
                            .textFieldStyle(.roundedBorder)
                            .font(.footnote)
                    }

                    HStack {
                        Text("⌘↩ to save")
                            .font(.footnote)
                            .foregroundStyle(SjelText.secondary)
                        Spacer()
                        Button("Save to Vault") {
                            saveNewCard()
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSaveNewCard)
                    }
                }
                .onAppear { addFormFocused = true }
            }

            if filteredLearningCards.isEmpty {
                SjelCard {
                    Text("No \(learnFilter.rawValue.lowercased()) cards yet.").foregroundStyle(SjelText.secondary)
                    Button("Show All") { showCards(.all) }.buttonStyle(.glass)
                }
            } else {
                learnCard(card)
                HStack {
                    Button("Back", systemImage: "chevron.left") { stepLearnCard(-1) }
                        .buttonStyle(.glass)
                    Spacer()
                    if card.kind == .vocab {
                        Button(isVocabRevealed ? "Hide Meaning" : "Show Meaning") { toggleMeaning() }
                            .buttonStyle(.glassProminent)
                    }
                    Spacer()
                    Button { stepLearnCard(1) } label: {
                        HStack(spacing: SjelSpacing.xs) { Text("Next"); Image(systemName: "chevron.right") }
                    }
                    .buttonStyle(.glass)
                }
            }
        }
    }

    private func learnCard(_ card: MacLearningCard) -> some View {
        let isFavorite = learning.favoriteIDs.contains(card.id)
        return SjelCard {
            HStack(spacing: SjelSpacing.s) {
                Label([card.kind.rawValue, card.tag ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), systemImage: card.kind.systemImage)
                    .lineLimit(1)
                Spacer()
                Text("\(safeLearnIndex + 1) of \(filteredLearningCards.count)").monospacedDigit()
                Button(isFavorite ? "Remove from Saved" : "Save Card", systemImage: isFavorite ? "heart.fill" : "heart") {
                    learning.toggleFavorite(card)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(isFavorite ? AnyShapeStyle(.pink) : AnyShapeStyle(SjelText.secondary))
            }
            .font(.footnote)
            .foregroundStyle(SjelText.secondary)

            if card.kind == .vocab {
                VStack(alignment: .leading, spacing: SjelSpacing.s) {
                    HStack(spacing: SjelSpacing.s) {
                        Text(card.title).font(.title2.weight(.bold))
                        Button("Speak", systemImage: "speaker.wave.2") { LearningSpeech.shared.speak(card.title, tag: card.tag) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                    if isVocabRevealed {
                        Text(card.snippet)
                        if let example = card.example, !example.isEmpty {
                            Text(example).font(.callout.italic()).foregroundStyle(SjelText.secondary)
                        }
                    } else {
                        Text("Space shows the meaning").font(.footnote).foregroundStyle(SjelText.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 90, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { toggleMeaning() }
            } else {
                VStack(alignment: .leading, spacing: SjelSpacing.s) {
                    if card.kind == .concept || card.kind == .claim || card.kind == .learning {
                        Text(card.title).font(.headline)
                    }
                    Text(card.kind == .affirmation ? "“\(card.snippet)”" : card.snippet)
                        .font(card.kind == .affirmation || card.kind == .quote ? .system(.body, design: .serif) : .body)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 90, alignment: .leading)
            }

            HStack {
                Text(card.sourcePath ?? "Starter deck").lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Shuffle", systemImage: "shuffle") { shuffleLearnCard() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Show a random card")
            }
            .font(.footnote)
            .foregroundStyle(SjelText.secondary)
        }
    }

    private func toggleMeaning() {
        withAnimation(reduceMotion ? nil : .spring(response: 0.25)) { isVocabRevealed.toggle() }
    }

    private func showCards(_ filter: LearningCardFilter) {
        learnFilter = filter
        learnIndex = 0
        isVocabRevealed = false
    }

    private func saveNewCard() {
        guard canSaveNewCard else { return }
        learning.addCard(
            kind: newKind,
            title: newTitle,
            snippet: newSnippet,
            example: newExample,
            tag: newTag
        )
        newTitle = ""
        newSnippet = ""
        newExample = ""
        newTag = ""
        learnFilter = .all
        learnIndex = 0
        isVocabRevealed = false
        showingAddForm = false
    }

    private func formatCountdown(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.up)))
        let m = total / 60
        let s = total % 60
        return String(format: "%02d:%02d", m, s)
    }

    private func stepLearnCard(_ step: Int) {
        let count = max(1, filteredLearningCards.count)
        learnIndex = ((learnIndex + step) % count + count) % count
        isVocabRevealed = false
        learning.selectCard(currentLearnCard)
    }

    private func shuffleLearnCard() {
        let count = filteredLearningCards.count
        guard count > 1 else { return }
        let current = safeLearnIndex
        var next = Int.random(in: 0..<count)
        if next == current { next = (current + 1) % count }
        learnIndex = next
        isVocabRevealed = false
        learning.selectCard(currentLearnCard)
    }

    private func chooseMode(_ mode: SoundscapeMode) {
        if mode == .sleep {
            // The planned night sound, not always Deep Drift.
            sleep.sound.apply(to: soundscape)
            onOpenTool(.soundscape)
        } else {
            soundscape.mode = mode
        }
    }

    private var soundscapeCard: some View {
        let suggestion = soundscape.personalSuggestion
        return SjelCard(padding: SjelSpacing.m) {
            HStack(spacing: SjelSpacing.m) {
                Button { onOpenTool(.soundscape) } label: {
                    HStack(spacing: SjelSpacing.m) {
                        SoundscapeLiveOrb(player: soundscape)
                            .frame(width: 36, height: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: SjelSpacing.xs) {
                                Text(soundscape.soundTitle).font(.headline)
                                if soundscape.routeStatus.isHeadphones {
                                    Image(systemName: "headphones")
                                        .font(.footnote)
                                        .foregroundStyle(SjelText.secondary)
                                        .help(soundscape.routeStatus.outputName)
                                }
                            }
                            Text(soundStatus)
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(SjelText.secondary)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(soundscape.healthSummary?.adaptiveInsight ?? soundscape.mode.subtitle)
                .accessibilityLabel("Open Soundscape in Sjel: \(soundscape.soundTitle), \(soundStatus)")

                Spacer(minLength: 0)

                Button(soundscape.isPlaying ? "Pause" : "Play", systemImage: soundscape.isPlaying ? "pause.fill" : "play.fill") {
                    soundscape.togglePlayPause()
                }
                .labelStyle(.iconOnly)
                .contentTransition(.symbolEffect(.replace))
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .controlSize(.large)
            }

            HStack(spacing: SjelSpacing.s) {
                Image(systemName: "speaker.fill")
                    .font(.footnote)
                    .foregroundStyle(SjelText.secondary)
                    .accessibilityHidden(true)
                Slider(value: $soundscape.volume, in: 0...1)
                    .controlSize(.small)
                    .accessibilityLabel("Soundscape volume")
            }

            // Spacing 0 keeps neighbouring chips apart. A container outside the scroll view would draw over More.
            HStack(spacing: SjelSpacing.s) {
                ScrollView(.horizontal) {
                    GlassEffectContainer(spacing: 0) {
                        HStack(spacing: SjelSpacing.xs) {
                            ForEach(soundscape.quickModes) { mode in
                                SjelChip(mode.title, size: .compact, isSelected: soundscape.mode == mode && !soundscape.isOwnSound) { chooseMode(mode) }
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
                Menu("More") {
                    ForEach(SoundscapeMode.allCases.filter { $0 != .bedside && !soundscape.quickModes.contains($0) }) { mode in
                        Button(mode.title, systemImage: mode.systemImage) { chooseMode(mode) }
                    }
                }
                .font(.footnote)
                .buttonStyle(.glass)
                .controlSize(.small)
                .fixedSize()
            }

            if suggestion.mode != soundscape.mode {
                Button { soundscape.applyPersonalSuggestion() } label: {
                    HStack(spacing: SjelSpacing.s) {
                        Image(systemName: "wand.and.stars").foregroundStyle(Color.accentColor)
                        Text("For you: \(suggestion.title)").lineLimit(1)
                        Spacer(minLength: 0)
                        SjelChevron()
                    }
                    .font(.callout)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(suggestion.reason)
            }

            PlaybackProblem(player: soundscape)

            if soundscape.session.remainingSeconds != nil {
                ProgressView(value: soundscape.session.progress)
                    .controlSize(.mini)
                    .accessibilityLabel("Timer")
            }

            GlassEffectContainer(spacing: 0) {
                HStack(spacing: SjelSpacing.xs) {
                    Text("Timer").font(.footnote).foregroundStyle(SjelText.secondary)
                    Spacer(minLength: 0)
                    timerChip("25 min", minutes: 25)
                    timerChip("50 min", minutes: 50)
                    timerChip("∞", minutes: nil)
                        .accessibilityLabel("No timer")
                    SjelChip("Flow", size: .compact, isSelected: soundscape.flowCycle.isEnabled) { soundscape.toggleFlowCycle() }
                        .help("Repeat 25 minutes of focus and 5 minutes of break")
                }
            }
        }
    }

    /// What plays and how long, or what the sound is for.
    private var soundStatus: String {
        var parts: [String] = []
        if soundscape.flowCycle.isEnabled {
            let blocks = soundscape.flowCycle.completedFocusBlocks
            parts.append((soundscape.flowCycle.isBreak ? "Flow break" : "Flow focus") + (blocks > 0 ? " ×\(blocks)" : ""))
        } else if soundscape.isPlaying {
            parts.append("Playing")
        }
        if let remaining = soundscape.session.remainingSeconds { parts.append("\(formatCountdown(remaining)) left") }
        if soundscape.mode == .adaptive { parts.append(soundscape.circadianPhaseName) }
        return parts.isEmpty ? soundscape.healthSummary?.adaptiveInsight ?? soundscape.mode.subtitle : parts.joined(separator: " · ")
    }

    /// A second click starts the same time again.
    private func timerChip(_ label: String, minutes: Int?) -> some View {
        let isActive = !soundscape.flowCycle.isEnabled
            && soundscape.session.durationSeconds == minutes.map { TimeInterval($0 * 60) }
        return SjelChip(label, size: .compact, isSelected: isActive) {
            if soundscape.flowCycle.isEnabled { soundscape.toggleFlowCycle() }
            if let minutes {
                soundscape.startTimedSession(minutes: minutes)
            } else {
                soundscape.clearTimer()
            }
        }
    }

    private func commuteCard(_ snap: CommuteSnapshot) -> some View {
        let best = snap.recommended
        let line = best.map { $0.legsSummary.isEmpty ? $0.name : $0.legsSummary } ?? "Commute"
        return SjelCard(padding: SjelSpacing.m) {
            HStack(spacing: SjelSpacing.m) {
                Image(systemName: "tram.fill")
                    .foregroundStyle(snap.closedRoad != nil ? .orange : .green)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text([line, best?.p90Min.map { "\($0) min" }].compactMap(\.self).joined(separator: " · "))
                        .font(.headline)
                        .lineLimit(1)
                    Text(commuteDetail(snap))
                        .font(.footnote)
                        .foregroundStyle(SjelText.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .help(best?.name ?? snap.headline)
                Spacer(minLength: 0)
                Button {
                    Task {
                        commuteRefreshing = true
                        let result = await CommuteSnapshot.refresh(reverse: Calendar.current.component(.hour, from: .now) >= 14)
                        if let next = result.snapshot { commuteSnapshot = next }
                        commuteRefreshing = false
                    }
                } label: {
                    if commuteRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh Commute", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(commuteRefreshing)
                .help("Check the live commute again")
            }
        }
    }

    /// The time is the 90th percentile, so the trip takes no longer in 9 of 10 cases.
    private func commuteDetail(_ snap: CommuteSnapshot) -> String {
        var parts = snap.closedRoad.map { ["\($0.name) closed"] } ?? []
        if let best = snap.recommended {
            if best.p90Min != nil { parts.append("9 of 10 trips are faster") }
            parts.append("transfers \(best.transferConfidencePct) % sure")
        } else {
            parts.append(snap.headline)
        }
        return parts.joined(separator: " · ")
    }

    private var sonyCard: some View {
        SjelCard(padding: SjelSpacing.m) {
            HStack(spacing: SjelSpacing.m) {
                Button { onOpenTool(.sonyHeadphones) } label: {
                    HStack(spacing: SjelSpacing.m) {
                        Image(systemName: "headphones").frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Headphones").font(.headline)
                            Text(sony.isRFCOMMConnected ? "Connected" : sony.isConnecting ? "Connecting…" : sonyDeviceName)
                                .font(.footnote)
                                .foregroundStyle(SjelText.secondary)
                                .lineLimit(1)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Open the headphone settings")
                .contextMenu {
                    if sony.isRFCOMMConnected { Button("Disconnect") { sony.disconnect() } }
                    Button("Settings…") { onOpenTool(.sonyHeadphones) }
                }
                Spacer(minLength: 0)
                if sony.isRFCOMMConnected {
                    Picker("Noise control", selection: $sony.ancMode) {
                        Text("ANC").tag(SonyANCMode.noiseCancelling)
                        Text("Ambient").tag(SonyANCMode.ambient)
                        Text("Off").tag(SonyANCMode.off)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                } else {
                    Button("Connect") { sony.connect() }
                        .buttonStyle(.glass)
                        .disabled(sony.isConnecting)
                }
            }

            Text(sony.statusText)
                .font(.footnote)
                .foregroundStyle(SjelText.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if sony.isRFCOMMConnected {
                if sony.ancMode == .ambient {
                    HStack(spacing: SjelSpacing.s) {
                        Text("Level").foregroundStyle(SjelText.secondary)
                        Slider(value: $sony.ambientLevel, in: 1...20, step: 1)
                            .labelsHidden()
                            .accessibilityLabel("Ambient level")
                        Text("\(Int(sony.ambientLevel))").monospacedDigit().frame(width: 20, alignment: .trailing)
                        Toggle("Voice", isOn: $sony.focusOnVoice).toggleStyle(.checkbox)
                    }
                    .font(.footnote)
                    .controlSize(.small)
                }
                HStack {
                    Toggle("Match the sound", isOn: $sony.autoSyncWithSoundscape)
                        .toggleStyle(.checkbox)
                        .help("Switch noise control with the Soundscape mode")
                    Spacer()
                    Button("Disconnect") { sony.disconnect() }
                        .buttonStyle(.borderless)
                }
                .font(.footnote)
            }
        }
    }

    private var sonyDeviceName: String {
        sony.devices.first { $0.address == sony.selectedDeviceAddress }?.name ?? "No paired Sony device"
    }

    private func photoResumeCard(_ summary: String) -> some View {
        Button { onOpenTool(.photoReview) } label: {
            SjelCard(padding: SjelSpacing.m) {
                HStack(spacing: SjelSpacing.m) {
                    Image(systemName: "photo.on.rectangle.angled").foregroundStyle(Color.accentColor).frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Resume Photo Review").font(.headline)
                        Text(summary).font(.footnote.monospacedDigit()).foregroundStyle(SjelText.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    SjelChevron()
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    nonisolated private static func loadPhotoResumeSummary() -> String? {
        let store = ReviewStore(url: SjelPaths.photoReviewState.appending(path: "session.json"))
        guard let session = try? store.load() else { return nil }
        let batchReviewed = session.marks.count
        if let progress = session.page.scopeProgress {
            let reviewed = progress.reviewed(inBatch: batchReviewed)
            return "Batch \(progress.batchNumber.formatted()) of \(progress.totalBatches.formatted()) · \(reviewed.formatted()) of \(progress.totalCount.formatted()) reviewed"
        }
        return "\(batchReviewed) of \(session.page.ids.count) reviewed in current batch"
    }

    /// The sidebar groups in the order of the sidebar.
    private var toolsCard: some View {
        SjelCard(padding: SjelSpacing.m) {
            HStack(alignment: .top, spacing: SjelSpacing.m) {
                toolColumn(.plan)
                toolColumn(.home)
            }
        }
    }

    private func toolColumn(_ group: SjelTool.Group) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(group.rawValue)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(SjelText.secondary)
                .padding(.leading, SjelSpacing.s)
                .padding(.bottom, SjelSpacing.xs)
                .accessibilityAddTraits(.isHeader)
            ForEach(group.tools.filter { $0.isShown() && !$0.info.leftOut.contains(.popover) }, id: \.self) { tool in
                MenuBarToolRow(title: tool.info.title, icon: tool.info.symbol) { onOpenTool(tool) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var systemCard: some View {
        SjelCard(spacing: SjelSpacing.xs, padding: SjelSpacing.m) {
            MenuBarToolRow(title: "Apps & Security", icon: "shield.lefthalf.filled", detail: needsYouText) {
                if securityAlertCount > 0 { onOpenSecurity() } else { onOpenTool(.appsInventory) }
            }
            MenuBarToolRow(title: "Builds and Devices", icon: "hammer", detail: buildStatus,
                           chevron: showingDeveloperBuilds ? "chevron.down" : "chevron.right") {
                withAnimation(reduceMotion ? nil : .snappy) { showingDeveloperBuilds.toggle() }
            }
            .accessibilityValue(showingDeveloperBuilds ? "Expanded" : "Collapsed")
            if showingDeveloperBuilds { buildControls }
        }
    }

    private var buildStatus: String {
        if updater.isUpdating || updater.isDeployingIOS { return "Working…" }
        if updater.isDiscoveringDevices { return "Checking devices…" }
        return updater.updateAvailable ? "Update available" : "Up to date"
    }

    private var buildControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button(updater.readyToInstall ? "Install Mac" : "Rebuild Mac") {
                    updater.rebuildAndRelaunch()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(updater.isUpdating)

                if let phone = updater.availablePhoneName {
                    Button(updater.availableWatchName == nil ? "Deploy \(phone)" : "Deploy \(phone) + Watch") {
                        updater.deployToPhone()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(updater.isDeployingIOS || updater.isDiscoveringDevices)
                } else {
                    Text(updater.isDiscoveringDevices ? "Checking devices…"
                         : updater.deviceDiscoveryError ?? "iPhone not reachable: unlock it or connect the cable")
                        .font(.footnote)
                        .foregroundStyle(SjelText.secondary)
                }
            }

            HStack(spacing: 6) {
                Button("Deploy All") { updater.deployEverywhere() }
                    .fontWeight(.semibold)
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(updater.isDeployingIOS || updater.isUpdating || updater.isDiscoveringDevices)
                    .help("iPhone and Watch first (when reachable), then rebuild and relaunch the Mac app")
                if updater.watchRetryAvailable {
                    Button("Retry Watch") { updater.deployWatchOnly() }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(updater.isDeployingIOS)
                        .help("Unlock the Watch first. Installs the Watch app from the last iPhone build, no rebuild.")
                }
                Spacer()
                Button("Refresh Devices", systemImage: "arrow.clockwise") { Task { await updater.refreshDevices() } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(updater.isDiscoveringDevices)
            }

            if let status = updater.iosDeployStatus {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(SjelText.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.leading, SjelSpacing.s)
        .task { await updater.refreshDevices() }
    }

    private var updateBanner: some View {
        SjelCard(padding: SjelSpacing.m) {
            HStack(spacing: SjelSpacing.s) {
                if updater.isUpdating {
                    ProgressView()
                        .controlSize(.small)
                    Text(updater.updatePhase ?? "Updating Mac app…")
                        .font(.footnote.weight(.medium))
                } else {
                    Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(updater.lastError == nil ? (updater.statusMessage ?? "Update available") : "Update failed")
                            .font(.footnote.weight(.semibold))
                        if let err = updater.lastError {
                            Text(err)
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                                .help(err)
                        }
                    }
                }
                Spacer()
                if !updater.isUpdating {
                    Button(updater.readyToInstall ? "Install & Relaunch" : "Rebuild & Relaunch") {
                        updater.rebuildAndRelaunch()
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                }
            }
        }
    }
}

/// One line that opens a tool: icon, title and an optional state.
private struct MenuBarToolRow: View {
    let title: String
    let icon: String
    var detail: String?
    var chevron: String?
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: SjelSpacing.s) {
                Image(systemName: icon).foregroundStyle(Color.accentColor).frame(width: 20)
                Text(title).lineLimit(1)
                Spacer(minLength: 2)
                if let detail { Text(detail).font(.footnote).foregroundStyle(SjelText.secondary).lineLimit(1) }
                if let chevron { Image(systemName: chevron).font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, SjelSpacing.s)
            .padding(.vertical, 5)
            .background(.primary.opacity(isHovered ? 0.08 : 0), in: .rect(cornerRadius: SjelRadius.inset))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
