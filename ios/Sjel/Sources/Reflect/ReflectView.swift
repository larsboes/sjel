import LearningKit
import SoundscapeKit
import SjelKit
import SwiftUI

struct ReflectView: View {
    @Environment(Vault.self) var vault
    @Environment(\.dynamicTypeSize) private var typeSize
    var store: ReflectStore
    var onStartBreathing: () -> Void

    @State private var selectedDay = Calendar.current.startOfDay(for: Date())
    @State private var showingCheckIn = false
    @State private var editingEntry: MoodEntry?
    @State private var preselectedMood: MoodLevel?
    @State private var subTab: SubTab = .journal

    // Learning & Affirmations deck state
    @State private var cardFilter: LearningCardFilter = .all
    @State private var filteredIndex: Int = 0
    @State private var isVocabRevealed = false
    @State private var dragOffset: CGFloat = 0
    @State private var showingDeckBrowser = false
    @State private var showingAddCard = false
    @State private var digestBanner: String?

    // Cached derived lists so body passes don't re-filter cards or re-scan entries repeatedly.
    @State private var cachedFilteredCards: [VaultLearningCard] = []
    @State private var cachedFilterCounts: [LearningCardFilter: Int] = [:]
    @State private var cachedDayEntries: [MoodEntry] = []
    @State private var cachedWeekMoods: [Date: MoodLevel] = [:]
    @State private var cachedLatestToday: MoodEntry?

    enum SubTab: String, CaseIterable {
        case journal = "Journal"
        case study = "Study"
        case insights = "Insights"
    }

    private var weekDays: [Date] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        return (0..<7).compactMap { cal.date(byAdding: .day, value: -6 + $0, to: today) }
    }

    private var dayEntries: [MoodEntry] { cachedDayEntries }

    private var latestToday: MoodEntry? { cachedLatestToday }

    private var filteredCards: [VaultLearningCard] { cachedFilteredCards }

    private var safeFilteredIndex: Int {
        let count = max(1, filteredCards.count)
        return ((filteredIndex % count) + count) % count
    }

    private var displayedCard: VaultLearningCard? {
        let list = filteredCards
        guard !list.isEmpty else { return nil }
        return list[safeFilteredIndex]
    }

    private func recomputeCardCache() {
        var counts: [LearningCardFilter: Int] = [:]
        for filter in LearningCardFilter.allCases {
            let list = filter.filter(store.learningCards, favorites: store.favoriteCardIDs)
            counts[filter] = list.count
            if filter == cardFilter {
                cachedFilteredCards = list
            }
        }
        cachedFilterCounts = counts
    }

    private func recomputeEntryCache() {
        let cal = Calendar.current
        cachedDayEntries = store.entries(on: selectedDay)
        cachedLatestToday = store.latestEntry(on: Date())
        var moods: [Date: MoodLevel] = [:]
        for day in weekDays {
            if let mood = store.entries.first(where: { cal.isDate($0.date, inSameDayAs: day) })?.mood {
                moods[day] = mood
            }
        }
        cachedWeekMoods = moods
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Picker("Reflect view", selection: $subTab) {
                    ForEach(SubTab.allCases, id: \.self) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("sjel.reflect.modePicker")
                .onChange(of: subTab) { _, tab in
                    SectionUse.record("reflect/\(tab.rawValue)")
                    if tab == .study, store.dueVocabCount > 0 {
                        cardFilter = .vocab
                        recomputeCardCache()
                        filteredIndex = cachedFilteredCards.firstIndex(where: { store.isDue($0) }) ?? 0
                        isVocabRevealed = false
                    }
                }

                if let error = store.lastError {
                    HStack(spacing: SjelSpacing.s) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Dismiss", systemImage: "xmark") {
                            store.lastError = nil
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(SjelText.secondary)
                    }
                    .padding(SjelSpacing.m)
                    .sjelCardSurface()
                }

                switch subTab {
                case .journal:
                    weekStrip
                    if !cachedWeekMoods.isEmpty {
                        SjelRhythmRibbon(samples: weekDays.map { day in
                            SjelRhythmSample(id: day.formatted(.iso8601.year().month().day()),
                                             mood: cachedWeekMoods[day].map { Double($0.score - 1) / 4 })
                        })
                        .padding(.horizontal, 4)
                        .accessibilityHidden(true) // The week strip already names each day and mood.
                    }
                    heroMoodOrbCard
                    if let latest = latestToday, latest.mood == .bad || latest.mood == .terrible {
                        breathingNudgeCard
                    }
                    timelineSection
                case .study:
                    learningDeckSection
                case .insights:
                    insightsSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .sjelBackdrop(hour: TodayClock.hour)
        .navigationTitle("Reflect")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    preselectedMood = nil
                    showingCheckIn = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                }
                .accessibilityLabel("New mood check-in")
            }
        }
        .refreshable {
            store.sync(vault: vault)
        }
        .onAppear {
            recomputeCardCache()
            recomputeEntryCache()
        }
        .onChange(of: store.learningCards) { _, _ in recomputeCardCache() }
        .onChange(of: store.favoriteCardIDs) { _, _ in recomputeCardCache() }
        .onChange(of: cardFilter) { _, _ in recomputeCardCache() }
        .onChange(of: store.entries) { _, _ in recomputeEntryCache() }
        .onChange(of: selectedDay) { _, _ in recomputeEntryCache() }
        .sheet(isPresented: $showingCheckIn) {
            MoodCheckInSheet(store: store, initialMood: preselectedMood)
                .environment(vault)
        }
        .sheet(item: $editingEntry) { entry in
            MoodCheckInSheet(store: store, editing: entry)
                .environment(vault)
        }
        .sheet(isPresented: $showingDeckBrowser) {
            LearningDeckSheet(
                store: store,
                initialFilter: cardFilter,
                onSelect: { card in
                    cardFilter = .all
                    if let idx = store.learningCards.firstIndex(where: { $0.id == card.id }) {
                        filteredIndex = idx
                    }
                    store.selectCard(card)
                    isVocabRevealed = false
                }
            )
            .environment(vault)
        }
        .sheet(isPresented: $showingAddCard) {
            AddLearningCardSheet(store: store) {
                cardFilter = .all
                filteredIndex = 0
                isVocabRevealed = false
            }
            .environment(vault)
        }
    }

    // MARK: - Week Strip

    private var weekStrip: some View {
        let cal = Calendar.current
        return HStack(spacing: 6) {
            ForEach(weekDays, id: \.self) { day in
                let isSelected = cal.isDate(day, inSameDayAs: selectedDay)
                let dayMood = cachedWeekMoods[day]
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selectedDay = day
                    }
                } label: {
                    VStack(spacing: 5) {
                        Text(day.formatted(.dateTime.weekday(.narrow)))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        Text(day.formatted(.dateTime.day()))
                            .font(.subheadline.weight(isSelected ? .bold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .foregroundStyle(.primary)
                        Circle()
                            .fill(dayMood?.accentColor.adaptive ?? Color.primary.opacity(0.14))
                            .frame(width: 6, height: 6)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : AnyShapeStyle(SjelSurface.card),
                                in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(day.formatted(date: .abbreviated, time: .omitted)), \(dayMood.map { "mood \($0.title)" } ?? "no check-in")")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    // MARK: - Hero Mood Orb

    private var heroMoodOrbCard: some View {
        let activeMood = dayEntries.first?.mood
        let accent = activeMood?.accentColor.adaptive ?? ReflectPalette.calmTeal.adaptive

        return VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [accent.opacity(0.85), accent.opacity(0.35), .clear],
                            center: .center,
                            startRadius: 8,
                            endRadius: 58
                        )
                    )
                    .frame(width: 112, height: 112)
                Circle()
                    .strokeBorder(accent.opacity(0.45), lineWidth: 1)
                    .frame(width: 86, height: 86)
                Image(systemName: activeMood?.systemImage ?? "sparkles")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white)
            }

            VStack(spacing: 4) {
                Text(activeMood != nil ? "Feeling \(activeMood!.title)" : "How are you feeling now?")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(
                    activeMood != nil
                        ? "\(dayEntries.count) check-in\(dayEntries.count == 1 ? "" : "s") · tap a mood to log another"
                        : "Tap a mood to check in and save to your vault"
                )
                .font(.caption)
                .foregroundStyle(SjelText.secondary)
            }

            let moodLayout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8))
                : AnyLayout(HStackLayout(spacing: 6))
            moodLayout {
                ForEach(MoodLevel.allCases) { mood in
                    Button {
                        preselectedMood = mood
                        showingCheckIn = true
                    } label: {
                        Text(mood.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(mood.accentColor.adaptive.opacity(0.20), in: Capsule())
                            .overlay(Capsule().strokeBorder(mood.accentColor.adaptive.opacity(0.45), lineWidth: 1))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(SjelSpacing.l)
        .sjelCardSurface()
    }

    // MARK: - Breathing / Meditate Nudge

    private var breathingNudgeCard: some View {
        Button {
            onStartBreathing()
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
                        .fill(SoundscapeMode.meditate.accentColor.adaptive.opacity(0.20))
                        .frame(width: 42, height: 42)
                    Image(systemName: "wind")
                        .foregroundStyle(SoundscapeMode.meditate.accentColor.adaptive)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Deep Breathing & Meditate")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Start a calm Soundscape session to reset")
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                }
                Spacer()
                Image(systemName: "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(SoundscapeMode.meditate.accentColor.adaptive)
            }
            .padding(SjelSpacing.l)
            .sjelCardSurface()
        }
        .buttonStyle(.plain)
    }

    // MARK: - Learning, Vocab & Affirmations Deck

    private var learningDeckSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text("Learn & Reflect")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.primary)

                Spacer()

                Button {
                    showingDeckBrowser = true
                } label: {
                    let label = Label("Browse \(store.learningCards.count)", systemImage: "rectangle.stack")
                    if typeSize.isAccessibilitySize { label.labelStyle(.iconOnly) } else { label.lineLimit(1) }
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Button {
                    showingAddCard = true
                } label: {
                    Label("Add Card", systemImage: "plus").labelStyle(.iconOnly)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.small)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 0) {
                    HStack(spacing: SjelSpacing.s) {
                        ForEach(LearningCardFilter.allCases) { filter in
                            let count = cachedFilterCounts[filter] ?? 0
                            if filter == .all || count > 0 {
                                SjelChip(filter.rawValue, systemImage: filter.systemImage, count: filter == .all ? nil : "\(count)",
                                         size: .compact, isSelected: cardFilter == filter) {
                                    cardFilter = filter
                                    filteredIndex = 0
                                    isVocabRevealed = false
                                }
                            }
                        }
                    }
                }
            }

            if let card = displayedCard {
                deckCardView(card)
            } else {
                ContentUnavailableView {
                    Label("No \(cardFilter.rawValue) Cards", systemImage: cardFilter.systemImage)
                } description: {
                    Text(cardFilter == .saved ? "Tap the heart on any card to save it here." : "No cards match this filter yet.")
                } actions: {
                    if cardFilter != .all {
                        Button("Reset Filter") {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                cardFilter = .all
                                filteredIndex = 0
                                isVocabRevealed = false
                            }
                        }
                        .buttonStyle(.glass)
                    }
                }
                .padding(.vertical, 16)
                .sjelCardSurface()
            }
        }
    }

    private func deckCardView(_ card: VaultLearningCard) -> some View {
        let isFav = store.favoriteCardIDs.contains(card.id)
        let isMastered = store.masteredCardIDs.contains(card.id)
        let accent = card.kind.accentColor.adaptive

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                let pillLayout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: SjelSpacing.xs))
                    : AnyLayout(HStackLayout(spacing: SjelSpacing.s))
                pillLayout {
                    SjelStatusPill(text: card.kind.rawValue, systemImage: card.kind.systemImage, tint: accent)
                    if let tag = card.tag, !tag.isEmpty {
                        SjelStatusPill(text: tag)
                    } else if let maturity = card.maturity, !maturity.isEmpty {
                        SjelStatusPill(text: maturity)
                    }
                }
                .lineLimit(1)

                Spacer()

                Text("\(safeFilteredIndex + 1) / \(max(1, filteredCards.count))")
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(SjelText.secondary)

                Button {
                    withAnimation(.spring(response: 0.25)) {
                        store.toggleFavorite(card)
                    }
                } label: {
                    Image(systemName: isFav ? "heart.fill" : "heart")
                        .font(.subheadline)
                        .foregroundStyle(isFav ? ReflectPalette.favorite.adaptive : Color.secondary)
                }
                .buttonStyle(.plain)
            }

            switch card.kind {
            case .vocab:
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(card.title)
                            .font(.system(.title2, design: .rounded, weight: .bold))
                            .foregroundStyle(.primary)
                        Button {
                            LearningSpeech.shared.speak(card.title, tag: card.tag)
                        } label: {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.caption)
                                .padding(6)
                                .background(accent.opacity(0.18), in: Circle())
                                .foregroundStyle(accent)
                        }
                        .buttonStyle(.plain)
                    }

                    if isVocabRevealed {
                        Text(card.snippet)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .transition(.opacity.combined(with: .move(edge: .top)))

                        if let example = card.example, !example.isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                Rectangle()
                                    .fill(accent.opacity(0.6))
                                    .frame(width: 2)
                                Text(example)
                                    .font(.caption.italic())
                                    .foregroundStyle(SjelText.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.top, 2)
                        }
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "hand.tap")
                                .font(.caption)
                            Text("Tap card to reveal meaning")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(accent.opacity(0.85))
                        .padding(.vertical, 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        isVocabRevealed.toggle()
                    }
                }

            case .affirmation:
                VStack(spacing: 8) {
                    Text("“\(card.snippet)”")
                        .font(.system(.title3, design: .serif, weight: .medium))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if card.title != "Personal Affirmation" && !card.title.isEmpty {
                        Text(card.title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(accent.opacity(0.85))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)

            case .quote:
                VStack(alignment: .leading, spacing: 8) {
                    Text(card.snippet)
                        .font(.system(.body, design: .serif))
                        .italic()
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if card.title != "Saved Quote" && !card.title.isEmpty {
                        Text("— \(card.title)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent.opacity(0.9))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

            case .concept, .claim, .learning:
                VStack(alignment: .leading, spacing: 6) {
                    Text(card.title)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(card.snippet)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                if card.kind == .vocab && isVocabRevealed {
                    HStack(spacing: 6) {
                        ForEach(ReviewCardRating.allCases) { rating in
                            let pillColor: Color = switch rating {
                            case .again: ReflectPalette.again.adaptive
                            case .good: accent
                            case .easy: ReflectPalette.mastered.adaptive
                            }
                            Button {
                                store.reviewCard(card, rating: rating)
                                stepFilteredCard(by: 1)
                            } label: {
                                Text(rating.rawValue).foregroundStyle(pillColor)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                        }
                    }
                } else if card.kind == .vocab {
                    Button {
                        withAnimation(.spring(response: 0.25)) {
                            store.toggleMastered(card)
                        }
                    } label: {
                        Label(isMastered ? "Mastered" : "Got it", systemImage: isMastered ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isMastered ? AnyShapeStyle(ReflectPalette.mastered.adaptive)
                                             : AnyShapeStyle(SjelText.secondary))
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                } else {
                    Text(card.sourcePath ?? "Starter deck")
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 4) {
                    Button {
                        stepFilteredCard(by: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.bold))
                            .frame(width: 34, height: 34)
                            .background(Color.primary.opacity(0.08), in: Circle())
                            .foregroundStyle(.primary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous card")

                    Button {
                        shuffleFilteredCard()
                    } label: {
                        Image(systemName: "shuffle")
                            .font(.caption.weight(.semibold))
                            .frame(width: 34, height: 34)
                            .background(Color.primary.opacity(0.08), in: Circle())
                            .foregroundStyle(SjelText.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Shuffle cards")

                    Button {
                        stepFilteredCard(by: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .frame(width: 34, height: 34)
                            .background(accent.opacity(0.24), in: Circle())
                            .overlay(Circle().strokeBorder(accent.opacity(0.4), lineWidth: 1))
                            .foregroundStyle(accent)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next card")
                }
            }
        }
        .padding(SjelSpacing.l)
        .sjelCardSurface()
        .offset(x: dragOffset)
        .gesture(
            DragGesture(minimumDistance: 20)
                .onChanged { value in
                    if abs(value.translation.width) > abs(value.translation.height) {
                        dragOffset = value.translation.width * 0.35
                    }
                }
                .onEnded { value in
                    let threshold: CGFloat = 45
                    if value.translation.width < -threshold {
                        stepFilteredCard(by: 1)
                    } else if value.translation.width > threshold {
                        stepFilteredCard(by: -1)
                    }
                    withAnimation(.spring(response: 0.25)) {
                        dragOffset = 0
                    }
                }
        )
    }

    private func stepFilteredCard(by step: Int) {
        let count = filteredCards.count
        guard count > 0 else { return }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            filteredIndex = ((filteredIndex + step) % count + count) % count
            isVocabRevealed = false
        }
        if let card = displayedCard {
            store.selectCard(card)
        }
    }

    private func shuffleFilteredCard() {
        let list = filteredCards
        guard list.count > 1 else { return }
        let current = safeFilteredIndex
        var next = Int.random(in: 0..<list.count)
        if next == current { next = (current + 1) % list.count }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            filteredIndex = next
            isVocabRevealed = false
        }
        if let card = displayedCard {
            store.selectCard(card)
        }
    }

    // MARK: - SubTab & Timeline / Insights

    private var subTabPicker: some View {
        Picker("View", selection: $subTab) {
            ForEach(SubTab.allCases, id: \.self) { tab in
                Text(tab.rawValue).tag(tab)
            }
        }
        .pickerStyle(.segmented)
    }

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if dayEntries.isEmpty {
                VStack(spacing: 6) {
                    Text("No check-ins on \(selectedDay.formatted(date: .abbreviated, time: .omitted))")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(SjelText.secondary)
                    Text("Tap a mood above or use the Home Screen widget to log one.")
                        .font(.caption)
                        .foregroundStyle(SjelText.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .sjelCardSurface()
            } else {
                ForEach(dayEntries) { entry in
                    HStack(alignment: .top, spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(entry.mood.accentColor.adaptive.opacity(0.20))
                                .frame(width: 36, height: 36)
                            Image(systemName: entry.mood.systemImage)
                                .font(.subheadline)
                                .foregroundStyle(entry.mood.accentColor.adaptive)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(entry.mood.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(entry.date.formatted(date: .omitted, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(SjelText.secondary)
                                Spacer()
                                Menu {
                                    Button("Edit Check-in", systemImage: "pencil") {
                                        editingEntry = entry
                                    }
                                    Button("Delete Check-in", systemImage: "trash", role: .destructive) {
                                        Task { await store.deleteEntry(entry, vault: vault) }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.subheadline)
                                        .foregroundStyle(SjelText.secondary)
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("Check-in actions")
                            }

                            if !entry.emotions.isEmpty {
                                Text("You felt \(entry.emotions.joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                            }
                            if !entry.triggers.isEmpty {
                                Text("Triggers: \(entry.triggers.joined(separator: ", "))")
                                    .font(.caption)
                                    .foregroundStyle(entry.mood.accentColor.adaptive)
                            }
                            if !entry.note.isEmpty {
                                Text(entry.note)
                                    .font(.caption)
                                    .foregroundStyle(SjelText.secondary)
                                    .padding(.top, 2)
                            }
                        }
                    }
                    .padding(SjelSpacing.l)
                    .sjelCardSurface()
                }
            }
        }
    }

    private var insightsSection: some View {
        ReflectInsightsChartView(store: store, digestBanner: $digestBanner)
    }
}
