import Photos
import SjelKit
import SwiftUI

private enum ReviewFilter: String, CaseIterable, Identifiable {
    case priority = "Suggested", all = "All", similar = "Similar groups", references = "References", decisions = "Decisions only"
    var id: Self { self }
}

public struct PhotoReviewSelection {
    public var keep: [Shot] = []
    public var hold: [Shot] = []
    public var discard: [Shot] = []
    public var focused: Shot? = nil
    public var setMark: ((String, ReviewMark?) -> Void)? = nil
    public var isEmpty: Bool { keep.isEmpty && hold.isEmpty && discard.isEmpty }

    static func forBatch(_ shots: [Shot], marks: [String: ReviewMark], focused: Shot?, excluding queued: Set<String>) -> Self {
        var selection = Self()
        for shot in shots where !queued.contains(shot.id) {
            switch marks[shot.id] {
            case .keep: selection.keep.append(shot)
            case .hold: selection.hold.append(shot)
            case .discard: selection.discard.append(shot)
            case .skip, nil: break
            }
        }
        if let focused, !queued.contains(focused.id) { selection.focused = focused }
        return selection
    }
}

/// The host owns journal picks; they are never stored as Photos review marks.
public struct JournalReview {
    let source: ReviewSource
    let includes: (String) -> Bool
    let toggle: (Shot) -> Void

    public init(source: ReviewSource, includes: @escaping (String) -> Bool, toggle: @escaping (Shot) -> Void) {
        self.source = source
        self.includes = includes
        self.toggle = toggle
    }
}

struct JournalPickButton: View {
    let shot: Shot
    let journal: JournalReview

    var body: some View {
        let picked = journal.includes(shot.id)
        Button(picked ? "Shortlisted" : "Add to Journal", systemImage: picked ? "checkmark.circle.fill" : "plus.circle") {
            journal.toggle(shot)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(picked ? "Remove from journal shortlist" : "Add to journal shortlist")
        .help(picked ? "Remove from the shortlist; nothing is deleted." : "Add to the shortlist for this trip.")
    }
}

public struct ReviewWindow<Actions: View>: View {
    private let actions: (PhotoReviewSelection) -> Actions
    private let offersAlbumReview: Bool
    private let journal: JournalReview?
    private let onExtractReference: ((Shot, @escaping () -> Void) -> Void)?
    private let onExportCutout: ((Shot) -> Void)?
    @Environment(\.undoManager) private var windowUndo
    @State private var fallbackUndo = UndoManager()
    @State private var progress: ReviewProgress
    @State private var reviewLater: ReviewLaterQueue?
    @State private var showsReviewLater = false
    @State private var groups: [ShotGroup] = []
    @State private var suggestions: [ReviewSection] = []
    @State private var batchSize: ReviewBatchSize
    @AppStorage("photoReview.albumOrder") private var albumOrder = ReviewOrder.newest
    private let scoreCacheURL: URL?
    @State private var allowDownload = false
    @State private var loading = false
    @State private var scanTask: Task<Void, Never>?
    @State private var loaded = false
    @State private var filter = ReviewFilter.priority
    @State private var status = "Review a batch before making any changes in Photos."
    @State private var pending: ReviewScan?
    @State private var confirmAdvance = false
    @State private var showsAlbums = false
    @State private var queuedAlbumIDs: [String]?
    @State private var albumNames: [String: String] = [:]
    @State private var comparison: ReviewComparison?
    @State private var unmarkedOnly = false
    @State private var showScoreCull = false
    @State private var bulkDiscardThreshold: Double = 30
    @State private var scrollTargetID: String?
    @State private var scrollNonce = 0
    @State private var expandedResolvedGroups: Set<String> = []
    @State private var hudMessage: String?
    @State private var hudTask: Task<Void, Never>?
    @State private var today = ReviewDay(.now)
    @FocusState private var gridFocused: Bool

    public init(sessionURL: URL? = nil, defaultSize: ReviewBatchSize = .quick, offersAlbumReview: Bool = false,
                journal: JournalReview? = nil,
                onExtractReference: ((Shot, @escaping () -> Void) -> Void)? = nil,
                onExportCutout: ((Shot) -> Void)? = nil,
                @ViewBuilder actions: @escaping (PhotoReviewSelection) -> Actions) {
        self.actions = actions
        self.offersAlbumReview = offersAlbumReview
        self.journal = journal
        self.onExtractReference = onExtractReference
        self.onExportCutout = onExportCutout
        _progress = State(initialValue: ReviewProgress(sessionURL: sessionURL))
        _reviewLater = State(initialValue: journal == nil ? sessionURL.map {
            ReviewLaterQueue(url: $0.deletingLastPathComponent().appending(path: "review-later.json"))
        } : nil)
        _batchSize = State(initialValue: defaultSize)
        scoreCacheURL = journal == nil ? sessionURL.map { $0.deletingLastPathComponent().appending(path: "scores.json") } : nil
    }

    private var undo: UndoManager { windowUndo ?? fallbackUndo }
    private var session: ReviewSession? { progress.session }
    private var marks: [String: ReviewMark] { session?.marks ?? [:] }
    private var allShots: [Shot] { groups.flatMap(\.shots) }
    private var shownShots: [Shot] { visibleSections.flatMap(\.shots) }
    private var focusedID: String? { session?.focus }
    private var scopeTitle: String {
        if journal != nil { return "Trip Journal" }
        guard let ids = session?.page.albumIDs, !ids.isEmpty else { return "Whole Library" }
        let names = ids.compactMap { albumNames[$0] }
        let order = session?.page.order == .lowestScore ? " · lowest score first" : ""
        if names.count == 1 { return "Album: \(names[0])" + order }
        if names.count > 1 { return "Albums: \(names.prefix(2).joined(separator: ", "))" + (names.count > 2 ? " +\(names.count - 2)" : "") + order }
        return (ids.count == 1 ? "Selected Album" : "\(ids.count) Selected Albums") + order
    }
    private var scopeIcon: String {
        if journal != nil { return "book" }
        return session?.page.albumIDs != nil ? "photo.on.rectangle" : "photo.stack"
    }
    private var unresolvedComparisonSections: [ReviewSection] {
        suggestions.filter { section in
            section.isComparison && section.shots.count > 1 && section.shots.contains { !isReviewed($0.id) }
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            controls
            ReviewScopeHeader(
                scopeTitle: scopeTitle,
                scopeIcon: scopeIcon,
                status: status,
                scopeProgress: session?.page.scopeProgress,
                reviewedInBatch: reviewedTotal,
                batchCount: allShots.count,
                isJournal: journal != nil
            )
            if let message = progress.storageMessage ?? reviewLater?.message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.primary)
            }
            if !groups.isEmpty {
                HStack(spacing: SjelSpacing.m) {
                    Picker("Filter", selection: $filter) {
                        ForEach(ReviewFilter.allCases.filter { journal == nil || $0 != .decisions }) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 495)
                    if journal == nil {
                        Toggle("Unmarked", isOn: $unmarkedOnly)
                            .toggleStyle(.checkbox)
                            .help("Show only items without a decision yet.")
                    }
                    Button("Compare", systemImage: "rectangle.split.2x1") { openComparison(guided: journal == nil) }
                        .disabled(shownShots.isEmpty)
                        .help("Open side-by-side comparison for the selected photo (Space).")
                    if journal == nil, allShots.contains(where: { $0.signal != nil }) {
                        Toggle("Score Cull", systemImage: "chart.bar.xaxis", isOn: $showScoreCull)
                            .toggleStyle(.button)
                            .help("Show Vision score distribution and threshold bulk-flagging.")
                    }
                    Spacer()
                    if journal == nil { triageSummary }
                }.disabled(loading)
                if journal == nil, showScoreCull {
                    ScoreDistributionBar(
                        shots: allShots,
                        marks: marks,
                        queuedIDs: Set(reviewLater?.items.keys.map { $0 } ?? []),
                        threshold: $bulkDiscardThreshold,
                        onBulkFlag: { ids in
                            guard !ids.isEmpty else { return }
                            let updates = Dictionary(uniqueKeysWithValues: ids.map { ($0, ReviewMark?.some(.discard)) })
                            progress.setMarks(updates, focus: focusedID, undoManager: undo)
                            showHUD("Flagged \(ids.count) low-score stills as Discard?")
                        }
                    )
                    .disabled(loading)
                }
                if journal == nil {
                    let progressValue = session?.page.scopeProgress.map { Double($0.reviewed(inBatch: reviewedTotal)) } ?? Double(reviewedTotal)
                    let progressTotal = session?.page.scopeProgress.map { Double(max(1, $0.totalCount)) } ?? Double(max(1, allShots.count))
                    ProgressView(value: progressValue, total: progressTotal)
                        .progressViewStyle(.linear)
                }
                Divider()
                ZStack(alignment: .top) {
                    grid.disabled(loading)
                    Group {
                        if let hudMessage {
                            Text(hudMessage)
                                .font(.callout.weight(.semibold))
                                .padding(.horizontal, SjelSpacing.m)
                                .padding(.vertical, SjelSpacing.s)
                                .background(SjelSurface.card, in: Capsule())
                                .shadow(radius: 6, y: 2)
                                .padding(.top, SjelSpacing.s)
                                .transition(.opacity.combined(with: .scale(scale: 0.95)))
                                .allowsHitTesting(false)
                        }
                    }
                    .animation(.smooth(duration: 0.22), value: hudMessage)
                }
                ReviewShortcutsBar(isJournal: journal != nil, hasReviewLater: reviewLater != nil)
            } else {
                if journal == nil && session != nil { Text(reviewCount).monospacedDigit() }
                Spacer()
            }
            footer.disabled(loading)
        }
        .padding(SjelSpacing.l)
        .background(SjelSurface.canvas)
        .buttonStyle(.glass)
        .frame(minWidth: 660, minHeight: 530)
        .task {
            progress.restore()
            reviewLater?.reload()
            if let journal, !loaded, !loading {
                scan(session.map { .resume($0.page) } ?? .trip(journal.source, batchSize))
            } else if session != nil && !loaded {
                status = "You have a saved review on this Mac."
            }
        }
        .onDisappear { scanTask?.cancel() }
        .confirmationDialog("Finish this batch?", isPresented: $confirmAdvance, titleVisibility: .visible, presenting: pending) { request in
            Button("Continue without album") { scan(request) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(batchSummary.message)
        }
        .sheet(isPresented: $showsAlbums, onDismiss: startQueuedAlbumReview) {
            ReviewAlbumPicker(order: $albumOrder) { queuedAlbumIDs = $0; showsAlbums = false }
        }
        .sheet(item: $comparison, onDismiss: { gridFocused = true }) { request in
            ComparisonView(request: request, allowDownload: allowDownload,
                           mark: { marks[$0] }, update: { id, value in
                guard reviewLater?.contains(id) != true else { return }
                progress.setMark(value, id: id, focus: id, undoManager: undo)
            }, updateBatch: { batch in
                let filtered = batch.filter { reviewLater?.contains($0.key) != true }
                guard !filtered.isEmpty else { return }
                progress.setMarks(filtered, focus: focusedID, undoManager: undo)
            }, undoMark: { undo.undo() }, canUndo: { undo.canUndo }, journal: journal,
                reviewLater: reviewLater, deferShot: { keepForNow($0) },
                focus: { progress.focus($0); requestScroll(to: $0) },
                focusedID: { progress.session?.focus },
                onExtractReference: onExtractReference.map { handler in
                    { shot in
                        handler(shot) { markShotDiscardFromHost(shot.id) }
                    }
                },
                onExportCutout: onExportCutout)
        }
        .sheet(isPresented: $showsReviewLater, onDismiss: { gridFocused = true }) {
            if let reviewLater { ReviewLaterView(queue: reviewLater) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            today = ReviewDay(.now)
        }
    }

    private var controls: some View {
        HStack {
            Group {
                if loaded, journal == nil, let firstGroup = unresolvedComparisonSections.first, let firstShot = firstGroup.shots.first {
                    let count = unresolvedComparisonSections.count
                    Button("Compare \(count) Group\(count == 1 ? "" : "s")…", systemImage: "rectangle.split.2x1") {
                        openComparison(startingAt: firstShot, guided: true)
                    }
                    .buttonStyle(.glassProminent)
                    .help("Step through similar photo groups side-by-side and pick the best shot in each.")
                }
                if loaded {
                    Button("Reload previews", systemImage: "arrow.clockwise") {
                        if let session { scan(.resume(session.page)) }
                        else if let journal { scan(.trip(journal.source, batchSize)) }
                        else { scan(.latest(batchSize)) }
                    }
                } else {
                    Button(journal != nil ? "Load photos"
                           : session != nil ? "Continue review" : "Review latest \(batchSize.rawValue)") {
                        if let session { scan(.resume(session.page)) }
                        else if let journal { scan(.trip(journal.source, batchSize)) }
                        else { scan(.latest(batchSize)) }
                    }.buttonStyle(.glassProminent)
                }
                if offersAlbumReview {
                    Button("Review Albums…", systemImage: "photo.on.rectangle") { showsAlbums = true }
                }
                Menu {
                    Picker("Next batch size", selection: $batchSize) {
                        ForEach(ReviewBatchSize.allCases) { Text("\($0.rawValue) items").tag($0) }
                    }
                    Toggle("Fetch iCloud previews", isOn: $allowDownload)
                    if session != nil {
                        Divider()
                        if let journal {
                            Button("Back to First Batch") { scan(.trip(journal.source, batchSize)) }
                        } else {
                            Button("Restart from Latest…") { confirm(.latest(batchSize)) }
                        }
                    }
                } label: {
                    Label("Options (\(batchSize.rawValue))", systemImage: "slider.horizontal.3")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Batch size applies to the next new batch. Toggle iCloud preview downloads or restart.")
            }.disabled(loading)
            if loading {
                ProgressView().controlSize(.small)
                Button("Cancel Scan") {
                    scanTask?.cancel()
                    status = "Stopping after the current preview…"
                }
            }
            Spacer()
        }
    }

    private var footer: some View {
        HStack(spacing: SjelSpacing.m) {
            Text(journal != nil ? "Shortlist is separate from Photos." : progress.persists ? "Marks stay on this Mac." : "Marks reset when this window closes.")
                .font(.footnote).foregroundStyle(SjelText.secondary)
            Spacer()
            if let reviewLater {
                let due = reviewLater.dueCount(on: today)
                Button(due == 0 ? "Review Later…" : "Review Later (\(due) due)…", systemImage: "clock") {
                    today = ReviewDay(.now)
                    reviewLater.reload()
                    showsReviewLater = true
                }.help("Revisit temporary keeps from any batch. Only dated items due for review are counted here.")
            }
            if loaded {
                if !groups.isEmpty && journal == nil {
                    Button("Undo Mark", systemImage: "arrow.uturn.backward") { undo.undo() }
                        .labelStyle(.iconOnly).help("Undo last mark (⌘Z)").disabled(!undo.canUndo)
                    if reviewLater?.isReady != false {
                        actions(albumSelection).id(session?.page.ids)
                    }
                }
                if let next = session?.page.next {
                    let order = session?.page.order ?? .newest
                    let batchDone = journal == nil && !allShots.isEmpty && reviewedTotal == allShots.count
                    let label = journal != nil ? "Next Batch" : order == .lowestScore ? "Next batch…" : "Next older batch…"
                    if batchDone {
                        Button(label, systemImage: "arrow.right") {
                            confirm(.older(next, batchSize, albumIDs: session?.page.albumIDs, order: order))
                        }
                        .buttonStyle(.glassProminent)
                    } else {
                        Button(label, systemImage: "arrow.right") {
                            if let journal { scan(.trip(journal.source, batchSize, after: next)) }
                            else { confirm(.older(next, batchSize, albumIDs: session?.page.albumIDs, order: order)) }
                        }
                    }
                }
            }
        }
    }

    private var grid: some View {
        ScrollViewReader { scroller in
            ScrollView {
                let visible = visibleSections
                let autoBatch = journal == nil && (filter == .priority || filter == .similar)
                    ? quickResolveBatch(for: visible, existingMarks: marks, queued: queuedIDs)
                    : (updates: [:], groupCount: 0, discardCount: 0)
                if autoBatch.groupCount >= 2 {
                    HStack(spacing: SjelSpacing.m) {
                        Label(
                            "\(autoBatch.groupCount) obvious groups ready · keep \(autoBatch.groupCount) suggested & flag \(autoBatch.discardCount) discards",
                            systemImage: "sparkles"
                        )
                        .font(.callout)
                        Spacer()
                        Button("Approve \(autoBatch.groupCount) Obvious Groups") {
                            progress.setMarks(autoBatch.updates, focus: focusedID, undoManager: undo)
                            showHUD("Approved \(autoBatch.groupCount) obvious groups · ⌘Z to undo")
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)
                        .help("Resolves all bursts and tight visual matches with a clear keeper in one undoable step. Review Later and already-kept shots stay untouched.")
                    }
                    .padding(.horizontal, SjelSpacing.m)
                    .padding(.vertical, SjelSpacing.s)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: SjelRadius.inset))
                    .padding(.bottom, 6)
                }
                if visible.isEmpty {
                    Text(emptyFilterMessage)
                        .foregroundStyle(SjelText.secondary).padding(.vertical)
                }
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(visible) { group in
                        let decided = group.shots.count { isReviewed($0.id) }
                        let resolved = journal == nil && group.isComparison && decided == group.shots.count
                        let isCollapsed = resolved && !expandedResolvedGroups.contains(group.id)
                        VStack(alignment: .leading, spacing: SjelSpacing.s) {
                            HStack(spacing: SjelSpacing.s) {
                                Text(group.title).font(.headline)
                                if group.isComparison, journal == nil {
                                    Text(resolved ? "✓ Resolved" : "\(decided) of \(group.shots.count) decided")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .padding(.horizontal, SjelSpacing.s)
                                        .padding(.vertical, 2)
                                        .background((resolved ? Color.green : Color.secondary).opacity(0.14), in: Capsule())
                                        .foregroundStyle(.primary)
                                }
                                if group.isComparison, let first = group.shots.first {
                                    Spacer()
                                    if resolved {
                                        Button(isCollapsed ? "Show \(group.shots.count) Shots" : "Collapse",
                                               systemImage: isCollapsed ? "chevron.down" : "chevron.up") {
                                            withAnimation(.easeInOut(duration: 0.18)) {
                                                if isCollapsed {
                                                    expandedResolvedGroups.insert(group.id)
                                                } else {
                                                    expandedResolvedGroups.remove(group.id)
                                                }
                                            }
                                        }
                                        .controlSize(.small)
                                        .buttonStyle(.glass)
                                    }
                                    if journal == nil, !resolved, group.allowsQuickResolve, let keeper = group.keeper, reviewLater?.contains(keeper.id) != true {
                                        let discardCount = group.shots.count { $0.id != keeper.id && reviewLater?.contains($0.id) != true }
                                        let keeperNum = (group.shots.firstIndex { $0.id == keeper.id } ?? 0) + 1
                                        Button("Keep #\(keeperNum) & Discard \(discardCount)", systemImage: "sparkles") {
                                            resolveGroup(group, keeping: keeper.id)
                                        }
                                        .controlSize(.small)
                                        .help("Marks #\(keeperNum) (\(keeper.reason.rawValue)) as Keep and flags the other \(discardCount) shots as Discard?. Nothing is deleted; Review Later items stay untouched.")
                                    }
                                    if resolved {
                                        Button("Review Again…", systemImage: "rectangle.split.2x1") {
                                            openComparison(startingAt: first, guided: journal == nil)
                                        }
                                        .controlSize(.small)
                                        .buttonStyle(.glass)
                                    } else {
                                        Button("Compare Side-by-Side…", systemImage: "rectangle.split.2x1") {
                                            openComparison(startingAt: first, guided: journal == nil)
                                        }
                                        .controlSize(.small)
                                        .buttonStyle(.glassProminent)
                                    }
                                }
                            }
                            if isCollapsed {
                                resolvedGroupSummary(group)
                            } else {
                                if let note = group.note { Text(note).font(.callout).foregroundStyle(SjelText.secondary) }
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 228), spacing: SjelSpacing.m)], alignment: .leading, spacing: SjelSpacing.m) {
                                    ForEach(Array(group.shots.enumerated()), id: \.element.id) { idx, shot in
                                        card(
                                            shot,
                                            hint: group.keeper.flatMap { $0.id == shot.id ? $0.reason : nil },
                                            groupNumber: group.isComparison ? idx + 1 : nil,
                                            isComparison: group.isComparison
                                        ).id(shot.id)
                                    }
                                }
                            }
                            Divider()
                        }
                    }
                }
            }
            .focusable()
            .focusEffectDisabled()
            .focused($gridFocused)
            .onKeyPress(phases: .down, action: handleKey)
            .onChange(of: scrollNonce) { _, _ in
                if let target = scrollTargetID {
                    scroller.scrollTo(target)
                }
            }
            .onChange(of: filter) { _, _ in
                if !shownShots.contains(where: { $0.id == focusedID }) { progress.focus(shownShots.first?.id) }
                if let focusedID { requestScroll(to: focusedID) }
                gridFocused = true
            }
        }
    }

    private var emptyFilterMessage: String {
        switch filter {
        case .similar: "No similar groups match this filter."
        case .references: "No screenshots or possible references match this filter."
        default: "No items match this filter."
        }
    }

    private var visibleSections: [ReviewSection] {
        let base: [ReviewSection]
        switch filter {
        case .priority: base = suggestions
        case .similar: base = suggestions.filter(\.isComparison)
        case .references: base = referenceSection(groups).map { [$0] } ?? []
        case .all: base = reviewSections(groups).map {
            ReviewSection(shots: $0.shots, title: $0.title, note: $0.evidence?.explanation,
                          isComparison: $0.isComparison, evidence: $0.evidence)
        }
        case .decisions:
            let marked = allShots.filter { reviewLater?.contains($0.id) == true || (marks[$0.id].map { $0 != .skip } ?? false) }
            base = marked.isEmpty ? [] : [ReviewSection(shots: marked, title: "Your decisions")]
        }
        guard unmarkedOnly, filter != .decisions else { return base }
        return base.compactMap { section in
            let remaining = section.shots.filter { !isReviewed($0.id) }
            guard !remaining.isEmpty else { return nil }
            return ReviewSection(shots: remaining, title: section.title, note: section.note,
                                 isComparison: section.isComparison, evidence: section.evidence,
                                 keeper: section.keeper, category: section.category)
        }
    }

    private func isReviewed(_ id: String) -> Bool { reviewLater?.contains(id) == true || marks[id] != nil }

    private var reviewedTotal: Int {
        allShots.count { isReviewed($0.id) }
    }

    private var triageSummary: some View {
        let selection = albumSelection
        let keep = selection.keep.count, hold = selection.hold.count, discard = selection.discard.count
        return HStack(spacing: SjelSpacing.s) {
            Text(reviewCount).monospacedDigit()
            if keep + hold + discard > 0 {
                Text("(\(keep)K · \(hold)U · \(discard)D)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(SjelText.secondary)
            }
        }
    }

    private func showHUD(_ message: String) {
        hudTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) { hudMessage = message }
        hudTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) { hudMessage = nil }
        }
    }

    private var reviewCount: String {
        let ids = loaded ? allShots.map(\.id) : (session?.page.ids ?? [])
        return "\(ids.count { isReviewed($0) }) of \(ids.count) reviewed"
    }

    private var queuedIDs: Set<String> {
        Set(reviewLater?.items.keys.map { $0 } ?? [])
    }

    private var albumSelection: PhotoReviewSelection {
        var selection = PhotoReviewSelection.forBatch(
            allShots,
            marks: marks,
            focused: shownShots.first { $0.id == focusedID },
            excluding: queuedIDs
        )
        selection.setMark = { [progress, undo, reviewLater] id, mark in
            guard reviewLater?.contains(id) != true else { return }
            progress.setMark(mark, id: id, focus: progress.session?.focus, undoManager: undo)
        }
        return selection
    }

    private func markShotDiscardFromHost(_ id: String) {
        guard reviewLater?.contains(id) != true else { return }
        progress.setMark(.discard, id: id, focus: focusedID, undoManager: undo)
        showHUD("Marked Discard?")
    }

    private var batchSummary: ReviewBatchSummary {
        ReviewBatchSummary(session: session, queuedIDs: reviewLater?.isReady == true ? queuedIDs : nil,
                           albumSelection: offersAlbumReview && loaded && reviewLater?.isReady != false ? albumSelection : nil)
    }

    private func keepForNow(_ shot: Shot, moveFocus: Bool = false) {
        let next = shownShots.drop(while: { $0.id != shot.id }).dropFirst().first { !isReviewed($0.id) }
        guard reviewLater?.enqueue(shot) == true else { return }
        if moveFocus || unmarkedOnly {
            let firstUnreviewed = shownShots.first { !isReviewed($0.id) }
            progress.focus(next?.id ?? firstUnreviewed?.id ?? (unmarkedOnly ? nil : shot.id))
        }
        showHUD("Added to Review Later")
    }

    private func requestScroll(to id: String?) {
        guard let id else { return }
        scrollTargetID = id
        scrollNonce &+= 1
    }

    private func resolveGroup(_ group: ReviewSection, keeping keeperID: String) {
        guard reviewLater?.contains(keeperID) != true else { return }
        let queued = queuedIDs
        let discards = group.shots.map(\.id).filter { $0 != keeperID && !queued.contains($0) }
        var updates: [String: ReviewMark?] = [keeperID: .keep]
        for id in discards { updates[id] = .discard }
        progress.setMarks(updates, focus: keeperID, undoManager: undo)
        showHUD("Kept suggested · flagged \(discards.count) discard\(discards.count == 1 ? "" : "s")")
    }

    private func resolvedGroupSummary(_ group: ReviewSection) -> some View {
        let kept = group.shots.filter { marks[$0.id] == .keep }
        let discardedCount = group.shots.count { marks[$0.id] == .discard }
        let laterCount = group.shots.count { reviewLater?.contains($0.id) == true }
        let otherCount = group.shots.count - kept.count - discardedCount - laterCount
        var summaryParts: [String] = []
        if !kept.isEmpty { summaryParts.append("Kept \(kept.count)") }
        if discardedCount > 0 { summaryParts.append("Discarded \(discardedCount)") }
        if laterCount > 0 { summaryParts.append("Later \(laterCount)") }
        if otherCount > 0 { summaryParts.append("Other \(otherCount)") }

        return HStack(spacing: SjelSpacing.m) {
            HStack(spacing: SjelSpacing.s) {
                ForEach(kept.prefix(4)) { shot in
                    Group {
                        if let preview = shot.preview {
                            Image(decorative: preview, scale: 1)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.secondary.opacity(0.2)
                        }
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(.rect(cornerRadius: SjelRadius.inset))
                    .overlay(
                        RoundedRectangle(cornerRadius: SjelRadius.inset)
                            .strokeBorder(Color.green.opacity(0.7), lineWidth: 1.5)
                    )
                }
            }
            Text(summaryParts.joined(separator: " · "))
                .font(.callout)
                .foregroundStyle(SjelText.secondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, SjelSpacing.xs)
        .padding(.horizontal, SjelSpacing.s)
        .background(Color.green.opacity(0.06), in: RoundedRectangle(cornerRadius: SjelRadius.inset))
    }

    private func cardStatusPill(for shot: Shot) -> (text: String, color: Color)? {
        if let journal {
            return journal.includes(shot.id) ? ("✓ Shortlisted", .accentColor) : nil
        }
        if reviewLater?.contains(shot.id) == true {
            return ("◷ Later", .accentColor)
        }
        switch marks[shot.id] {
        case .keep: return ("✓ Keep", .green)
        case .hold: return ("⏸ Undecided", .orange)
        case .discard: return ("✕ Discard?", .red)
        case .skip: return ("→ Skip", .secondary)
        case nil: return nil
        }
    }

    private func card(_ shot: Shot, hint: KeeperHint.Reason?, groupNumber: Int? = nil, isComparison: Bool = false) -> some View {
        ReviewCardItemView(
            shot: shot,
            hint: hint,
            groupNumber: groupNumber,
            isFocused: shot.id == focusedID,
            isReviewed: isReviewed(shot.id),
            showPossibleReference: filter != .references && shot.kind != .screenshot && ReviewBucket(for: shot) == .reference,
            statusPill: cardStatusPill(for: shot),
            mark: marks[shot.id],
            journal: journal,
            reviewLater: reviewLater,
            onFocus: {
                progress.focus(shot.id)
                gridFocused = true
            },
            onCompare: {
                progress.focus(shot.id)
                openComparison(startingAt: shot, guided: isComparison && journal == nil)
            },
            onUpdateMark: { value in
                progress.setMark(value, id: shot.id, focus: shot.id, undoManager: undo)
                gridFocused = true
            },
            onDeferShot: {
                keepForNow($0)
                gridFocused = true
            },
            onExtractReference: (journal == nil && shot.kind != .video && (filter == .references || shot.isReferenceCandidate))
                ? onExtractReference.map { handler in
                    {
                        progress.focus(shot.id)
                        handler(shot) { markShotDiscardFromHost(shot.id) }
                    }
                }
                : nil
        )
    }

    private func handleKey(_ event: KeyPress) -> KeyPress.Result {
        if event.modifiers.contains(.command), event.characters.lowercased() == "z" {
            if event.modifiers.contains(.shift) {
                undo.redo()
                showHUD("Redid mark")
            } else {
                undo.undo()
                showHUD("Undid mark")
            }
            return .handled
        }
        guard event.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
        let shots = shownShots
        guard !shots.isEmpty else { return .ignored }
        let position = shots.firstIndex { $0.id == focusedID }
        switch event.key {
        case .leftArrow, .upArrow:
            let nextID = shots[max(0, (position ?? 0) - 1)].id
            progress.focus(nextID)
            requestScroll(to: nextID)
        case .rightArrow, .downArrow:
            let nextID = shots[min(shots.count - 1, (position ?? -1) + 1)].id
            progress.focus(nextID)
            requestScroll(to: nextID)
        case .space: openComparison(guided: journal == nil)
        default:
            if let journal {
                guard event.characters.lowercased() == "j" else { return .ignored }
                let shot = shots[position ?? 0]
                journal.toggle(shot)
                return .handled
            }
            guard let key = ReviewDecisionKey.parse(event.characters, hasReviewLater: reviewLater != nil) else {
                return .ignored
            }
            let index = position ?? 0
            let shot = shots[index]
            guard let mark = key.mark else {
                keepForNow(shot, moveFocus: true)
                requestScroll(to: focusedID)
                return .handled
            }
            guard reviewLater?.contains(shot.id) != true else {
                showHUD("Remove from Review Later before changing its mark")
                return .handled
            }
            let next = key.next(in: shots.map(\.id), after: index, reviewed: isReviewed)
            let nextFocus = shots[next ?? index].id
            progress.setMark(mark, id: shot.id, focus: nextFocus, undoManager: undo)
            if next != nil { requestScroll(to: nextFocus) }
            showHUD("Marked \(mark.title)")
        }
        return .handled
    }

    private func openComparison(startingAt first: Shot? = nil, guided: Bool = false) {
        guard let selected = first ?? shownShots.first(where: { $0.id == focusedID }) ?? shownShots.first else { return }
        if guided {
            let sections = visibleSections.filter(\.isComparison).compactMap { section in
                let id = section.shots[0].id
                return suggestions.first { $0.isComparison && $0.shots.contains { $0.id == id } }
            }
            if let walk = ReviewComparison(sections: sections, startingAt: selected.id) {
                comparison = walk
                return
            }
        }
        let candidates = groups.first(where: { $0.shots.contains(where: { $0.id == selected.id }) })?.shots ?? [selected]
        comparison = candidates.count == 1 && journal == nil
            ? ReviewComparison(singles: shownShots, selected: selected)
            : ReviewComparison(shots: candidates, selectedID: selected.id)
    }

    private func startQueuedAlbumReview() {
        guard let ids = queuedAlbumIDs else { return }
        queuedAlbumIDs = nil
        let request = ReviewScan.albums(ids, batchSize, albumOrder)
        if session == nil { scan(request) } else { confirm(request) }
    }

    private func confirm(_ request: ReviewScan) {
        pending = request
        confirmAdvance = true
    }

    private func scan(_ request: ReviewScan) {
        loading = true
        status = "Finding photos and videos…"
        let downloads = allowDownload
        let cacheURL = scoreCacheURL
        scanTask = Task {
            defer { loading = false; scanTask = nil }
            let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            guard !Task.isCancelled else { status = "Scan cancelled. Your marks were kept."; return }
            guard access == .authorized || access == .limited else {
                status = "Photos access was not granted. Check System Settings → Privacy & Security → Photos."
                return
            }
            let report: @MainActor @Sendable (Int, Int) -> Void = { done, total in
                if !Task.isCancelled && total > 0 { status = "Checking \(done) of \(total) items…" }
            }
            let work = Task.detached(priority: .userInitiated) {
                await loadReview(request, allowDownload: downloads, scoreCacheURL: cacheURL, report: report)
            }
            let result = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            guard !Task.isCancelled, let result else { status = "Scan cancelled. Your marks were kept."; return }
            guard !result.page.ids.isEmpty else {
                if case .older = request { status = "No older items are available. Current decisions were kept." }
                else if journal != nil { status = "No photos found. Check Photos access or change sources." }
                else { status = "No visible items found with the available Photos access." }
                return
            }
            let nextSuggestions = triageSections(result.groups)
            if case .resume = request {
                groups = result.groups
                suggestions = nextSuggestions
                let visible = shownShots
                if !visible.contains(where: { $0.id == focusedID }) {
                    progress.focus(visible.first(where: { !isReviewed($0.id) })?.id ?? visible.first?.id)
                }
            } else {
                let nextShots = nextSuggestions.lazy.flatMap(\.shots)
                let first = nextShots.first { !unmarkedOnly || reviewLater?.contains($0.id) != true }
                guard progress.start(result.page, focus: first?.id, undoManager: undo) else {
                    status = "The new batch wasn’t started."
                    return
                }
                groups = result.groups
                suggestions = nextSuggestions
                filter = .priority
            }
            let shots = allShots
            if let ids = result.page.albumIDs, !ids.isEmpty {
                albumNames = Dictionary(uniqueKeysWithValues: reviewAlbums().map { ($0.id, $0.title) })
            }
            let similar = groups.count(where: \.isComparison)
            let missing = shots.count { $0.preview == nil }
            let unavailable = result.page.ids.count - shots.count
            let scored = shots.count { $0.signal != nil }
            status = "\(shots.count) available · \(similar) similar groups · \(scored) stills scored"
                + (missing == 0 ? "" : " · \(missing) without previews")
                + (unavailable == 0 ? "" : " · \(unavailable) no longer available")
            if let ids = result.page.albumIDs { status += " · \(ids.count) selected album(s)" }
            if result.page.next == nil { status += " · Last batch" }
            loaded = true
            gridFocused = true
        }
    }
}

struct MarkButtons: View {
    let mark: ReviewMark?
    let update: (ReviewMark?) -> Void

    var body: some View {
        GlassEffectContainer(spacing: SjelSpacing.xs) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: SjelSpacing.xs) { buttons(ReviewMark.allCases) }
                VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                    HStack(spacing: SjelSpacing.xs) { buttons([.keep, .hold]) }
                    HStack(spacing: SjelSpacing.xs) { buttons([.discard, .skip]) }
                }
            }
        }
    }

    private func buttons(_ options: [ReviewMark]) -> some View {
        ForEach(options) { option in
            let selected = mark == option
            SjelChip(option.title, systemImage: selected ? "checkmark" : nil, tint: tint(for: option),
                     size: .compact, isSelected: selected) { update(selected ? nil : option) }
        }
    }

    private func tint(for option: ReviewMark) -> Color {
        switch option {
        case .keep: .green
        case .hold: .orange
        case .discard: .red
        case .skip: .secondary
        }
    }
}

extension Float {
    /// Vision's overallScore runs from -1 to 1; people read 0–100 more easily.
    var displayScore: Int { Int(((self + 1) * 50).rounded()) }
}

extension Shot {
    public var captureLabel: String {
        date?.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().second()) ?? "Unknown capture date"
    }

    var detailLabel: String {
        var components = [kind.rawValue, "\(width)×\(height)"]
        if let duration, duration.isFinite, duration >= 0 {
            components.append(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
        }
        if favorite { components.append("Favorite") }
        if let score = signal?.score { components.append("Score \(score.displayScore)") }
        if signal?.closedEyesCount ?? 0 > 0 { components.append("Blink?") }
        else if signal?.smileCount ?? 0 > 0 { components.append("Smile") }
        else if signal?.faceQuality != nil { components.append("Faces") }
        if isLensSmudged { components.append("Smudged lens") }
        if signal?.hasText == true { components.append("Text/Doc") }
        return components.joined(separator: " · ")
    }
    var cardSubtitle: String {
        var components: [String] = []
        if let score = signal?.score { components.append("Score \(score.displayScore)") }
        components.append(kind.rawValue)
        if let duration, duration.isFinite, duration >= 0 {
            components.append(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
        }
        if signal?.hasText == true { components.append("Text/Doc") }
        return components.joined(separator: " · ")
    }
}

/// Per-card view isolating hover state so moving the pointer never re-diffs the entire grid window.
private struct ReviewCardItemView: View {
    let shot: Shot
    let hint: KeeperHint.Reason?
    let groupNumber: Int?
    let isFocused: Bool
    let isReviewed: Bool
    let showPossibleReference: Bool
    let statusPill: (text: String, color: Color)?
    let mark: ReviewMark?
    let journal: JournalReview?
    let reviewLater: ReviewLaterQueue?
    let onFocus: () -> Void
    let onCompare: () -> Void
    let onUpdateMark: (ReviewMark?) -> Void
    let onDeferShot: (Shot) -> Void
    let onExtractReference: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        let showActions = isFocused || isHovered
        let preserveFullFrame = shot.kind == .screenshot || shot.isReferenceCandidate || showPossibleReference
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        RoundedRectangle(cornerRadius: SjelRadius.inset).fill(.quaternary)
                        if let preview = shot.preview {
                            if preserveFullFrame {
                                Image(decorative: preview, scale: 1)
                                    .resizable()
                                    .scaledToFit()
                                    .clipShape(.rect(cornerRadius: SjelRadius.inset))
                            } else {
                                Color.clear
                                    .overlay {
                                        Image(decorative: preview, scale: 1)
                                            .resizable()
                                            .scaledToFill()
                                    }
                                    .clipShape(.rect(cornerRadius: SjelRadius.inset))
                            }
                        } else {
                            Label("No preview available", systemImage: "photo").foregroundStyle(SjelText.secondary)
                        }
                    }
                    HStack(spacing: SjelSpacing.xs) {
                        if shot.isLensSmudged {
                            SjelStatusPill(text: "Smudged lens", tint: .orange)
                        }
                        if let pill = statusPill {
                            SjelStatusPill(text: pill.text, tint: pill.color)
                        }
                    }
                    .animation(.smooth(duration: 0.2), value: statusPill?.text)
                    .padding(SjelSpacing.xs)
                }

                if let groupNumber {
                    HStack(spacing: 3) {
                        if hint != nil {
                            Image(systemName: hint == .favorite ? "heart.fill" : "sparkles")
                                .font(.caption2)
                        }
                        Text(hint != nil ? "#\(groupNumber) Suggested" : "#\(groupNumber)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.black, in: Capsule())
                    .foregroundStyle(.white)
                    .padding(SjelSpacing.xs)
                }
            }
            .frame(height: 210)
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onCompare)
            .onTapGesture(count: 1, perform: onFocus)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Select \(shot.kind.rawValue), \(shot.captureLabel)")
            .accessibilityAddTraits(isFocused ? [.isButton, .isSelected] : .isButton)
            Text(shot.captureLabel).font(.callout.monospacedDigit()).textSelection(.enabled)
            Text(shot.cardSubtitle).font(.caption).foregroundStyle(SjelText.secondary)
            if let hint {
                Label(hint.rawValue, systemImage: hint == .favorite ? "heart.fill" : "sparkles")
                    .font(.caption).foregroundStyle(.primary)
            }
            if shot.isLensSmudged {
                Label("Smudged lens", systemImage: "aqi.medium")
                    .font(.caption).foregroundStyle(.primary)
            }
            if let closed = shot.signal?.closedEyesCount, closed > 0 {
                Label("Eyes closed?", systemImage: "eye.slash")
                    .font(.caption).foregroundStyle(.primary)
            } else if let smiles = shot.signal?.smileCount, smiles > 0 {
                Label("Smile", systemImage: "face.smiling")
                    .font(.caption).foregroundStyle(.primary)
            }
            if showPossibleReference {
                Label("Possible reference", systemImage: "doc.text").font(.caption).foregroundStyle(SjelText.secondary)
            }
            ZStack(alignment: .leading) {
                if showActions {
                    if let journal { JournalPickButton(shot: shot, journal: journal) }
                    else {
                        VStack(alignment: .leading, spacing: 5) {
                            ReviewDecisionButtons(
                                shot: shot,
                                mark: mark,
                                reviewLater: reviewLater,
                                update: onUpdateMark,
                                deferShot: onDeferShot
                            )
                            if let onExtractReference {
                                Button("Extract to Vault…", systemImage: "doc.text.viewfinder", action: onExtractReference)
                                    .controlSize(.small)
                                    .buttonStyle(.glass)
                                    .help("Run Vision OCR and save a Markdown note to Resources/Inbox/.")
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 24, alignment: .leading)
        }
        .padding(SjelSpacing.s)
        .background(isReviewed ? SjelSurface.inset : SjelSurface.card, in: .rect(cornerRadius: SjelRadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: SjelRadius.card)
                .strokeBorder(isFocused ? Color.accentColor : .clear, lineWidth: 2)
                .allowsHitTesting(false)
        )
        .onHover { isHovered = $0 }
    }
}
