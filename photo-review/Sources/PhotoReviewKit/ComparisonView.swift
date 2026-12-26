import AVKit
import PhotosUI
import SjelKit
import SwiftUI

struct ReviewComparison: Identifiable {
    struct Step {
        let shots: [Shot]
        var note: String? = nil
        var keeper: KeeperHint? = nil

        func pair(preferred id: String? = nil) -> (left: String, right: String?) {
            let left = shots.first { $0.id == id }?.id ?? shots[0].id
            return (left, shots.first { $0.id != left }?.id)
        }

        func discardCandidates(keeping leadID: String, excluding queued: Set<String> = []) -> [String] {
            shots.map(\.id).filter { $0 != leadID && !queued.contains($0) }
        }

        /// Returns the next undecided challenger after `currentRight` (wrapping around), skipping `leftID`,
        /// already-marked shots, and Review Later items.
        func nextChallenger(after currentRight: String?, excluding leftID: String,
                            marks: [String: ReviewMark], queued: Set<String>) -> String? {
            let ids = shots.map(\.id)
            guard ids.count > 1 else { return nil }
            let startIndex = currentRight.flatMap { ids.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            let ordered = Array(ids[min(startIndex, ids.count)...]) + Array(ids[..<min(startIndex, ids.count)])
            return ordered.first { id in
                id != leftID && id != currentRight && marks[id] == nil && !queued.contains(id)
            }
        }

        /// Steps through all non-lead shots in the group regardless of mark, for manual browsing.
        func adjacentChallenger(from currentRight: String?, direction: Int, excluding leftID: String) -> String? {
            let others = shots.map(\.id).filter { $0 != leftID }
            guard !others.isEmpty else { return nil }
            guard let currentRight, let idx = others.firstIndex(of: currentRight) else {
                return direction >= 0 ? others.first : others.last
            }
            let next = (idx + direction + others.count) % others.count
            return others[next]
        }

        func remainingChallengerCount(leadID: String, marks: [String: ReviewMark], queued: Set<String>) -> Int {
            shots.count { $0.id != leadID && marks[$0.id] == nil && !queued.contains($0.id) }
        }
    }

    let id = UUID()
    let steps: [Step]
    let initialIndex: Int
    let selectedID: String
    let guided: Bool

    init(singles: [Shot], selected: Shot) {
        let start = singles.firstIndex { $0.id == selected.id }
        steps = (start == nil ? [selected] : singles).map { Step(shots: [$0]) }
        initialIndex = start ?? 0
        selectedID = selected.id
        guided = false
    }

    init(shots: [Shot], selectedID: String, keeper: KeeperHint? = nil) {
        self.steps = [Step(shots: shots, keeper: keeper)]
        self.initialIndex = 0
        self.selectedID = selectedID
        self.guided = false
    }

    init?(sections: [ReviewSection], startingAt id: String) {
        let comparable = sections.filter { $0.isComparison && $0.shots.count > 1 }
        guard let index = comparable.firstIndex(where: { section in section.shots.contains { $0.id == id } }) else { return nil }
        self.steps = comparable.map { Step(shots: $0.shots, note: $0.note, keeper: $0.keeper) }
        self.initialIndex = index
        self.selectedID = id
        self.guided = true
    }
}

struct ComparisonView: View {
    let request: ReviewComparison
    let allowDownload: Bool
    let mark: (String) -> ReviewMark?
    let update: (String, ReviewMark?) -> Void
    let updateBatch: ([String: ReviewMark?]) -> Void
    let undoMark: () -> Void
    let canUndo: () -> Bool
    let journal: JournalReview?
    let reviewLater: ReviewLaterQueue?
    let deferShot: (Shot) -> Void
    let focus: (String) -> Void
    let focusedID: () -> String?
    let onExtractReference: ((Shot) -> Void)?
    let onExportCutout: ((Shot) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var comparisonFocused: Bool
    @State private var previews = ComparisonPreviews()
    @State private var index: Int
    @State private var left: String
    @State private var right: String?
    @State private var zoom = ComparisonZoom()
    @State private var hudMessage: String?
    @State private var hudTask: Task<Void, Never>?
    @State private var lastAutoAdvance: (fromIndex: Int, left: String, right: String?)?

    init(request: ReviewComparison, allowDownload: Bool, mark: @escaping (String) -> ReviewMark?,
         update: @escaping (String, ReviewMark?) -> Void,
         updateBatch: (([String: ReviewMark?]) -> Void)? = nil,
         undoMark: @escaping () -> Void, canUndo: @escaping () -> Bool,
         journal: JournalReview?, reviewLater: ReviewLaterQueue?, deferShot: @escaping (Shot) -> Void,
         focus: @escaping (String) -> Void, focusedID: @escaping () -> String?,
         onExtractReference: ((Shot) -> Void)? = nil, onExportCutout: ((Shot) -> Void)? = nil) {
        self.request = request
        self.allowDownload = allowDownload
        self.mark = mark
        self.update = update
        self.updateBatch = updateBatch ?? { batch in
            for (id, value) in batch { update(id, value) }
        }
        self.undoMark = undoMark
        self.canUndo = canUndo
        self.journal = journal
        self.reviewLater = reviewLater
        self.deferShot = deferShot
        self.focus = focus
        self.focusedID = focusedID
        self.onExtractReference = onExtractReference
        self.onExportCutout = onExportCutout
        _index = State(initialValue: request.initialIndex)
        let pair = request.steps[request.initialIndex].pair(preferred: request.selectedID)
        _left = State(initialValue: pair.left)
        _right = State(initialValue: pair.right)
    }

    private var step: ReviewComparison.Step { request.steps[index] }
    private var singleReview: Bool { journal == nil && step.shots.count == 1 }
    private var previewWindow: PreviewWindow {
        request.window(index: index, left: left, right: right) {
            mark($0) != nil || reviewLater?.contains($0) == true
        }
    }

    private var hasNext: Bool { index + 1 < request.steps.count }
    private var isComparingPair: Bool { right != nil && journal == nil }
    private var hasDetectedFaces: Bool { step.shots.contains { $0.signal?.primaryFaceRect != nil } }

    private var shouldSuggestFaceZoom: Bool {
        guard isComparingPair, !zoom.face, hasDetectedFaces else { return false }
        let leftShot = step.shots.first { $0.id == left }
        let rightShot = right.flatMap { id in step.shots.first { $0.id == id } }
        let hasBlink = (leftShot?.signal?.closedEyesCount ?? 0) > 0 || (rightShot?.signal?.closedEyesCount ?? 0) > 0
        let hasFaceDiff: Bool = if let lq = leftShot?.signal?.faceQuality, let rq = rightShot?.signal?.faceQuality {
            abs(lq - rq) >= 0.12
        } else {
            false
        }
        return hasBlink || hasFaceDiff
    }

    private var currentMarks: [String: ReviewMark] {
        var result: [String: ReviewMark] = [:]
        for shot in step.shots {
            if let value = mark(shot.id) { result[shot.id] = value }
        }
        return result
    }

    private var queuedIDs: Set<String> {
        Set(reviewLater?.items.keys.map { $0 } ?? [])
    }

    private var remainingChallengers: Int {
        step.remainingChallengerCount(leadID: left, marks: currentMarks, queued: queuedIDs)
    }

    private var leftNumber: Int {
        (step.shots.firstIndex { $0.id == left } ?? 0) + 1
    }

    private var rightNumber: Int? {
        right.flatMap { id in step.shots.firstIndex { $0.id == id }.map { $0 + 1 } }
    }

    private var discardableRestCount: Int {
        let protected = queuedIDs.union(currentMarks.compactMap { $0.value == .keep ? $0.key : nil })
        return step.discardCandidates(keeping: left, excluding: protected).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            ViewThatFits(in: .horizontal) {
                headerBar
                headerBar.labelStyle(.iconOnly)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if step.note != nil || shouldSuggestFaceZoom {
                HStack(spacing: SjelSpacing.m) {
                    if let note = step.note {
                        Text(note).font(.callout).foregroundStyle(SjelText.secondary)
                    }
                    Spacer(minLength: 4)
                    if shouldSuggestFaceZoom {
                        Button("Inspect Faces (F)", systemImage: "face.dashed") {
                            zoom.face = true
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .help("Zoom straight to both faces to check eyes and sharpness (F).")
                    }
                }
            }
            ZStack(alignment: .top) {
                let pair = [left, right].compactMap { id in step.shots.first { $0.id == id } }
                ComparisonSurface(items: pair, previews: previews, allowDownload: allowDownload, zoom: $zoom) { shot, lead in
                    paneHeader(shot: shot, isLead: lead)
                } footer: { shot, lead in
                    comparisonInsights(shot: shot, other: pair.first { $0.id != shot.id })
                    paneActions(shot: shot, isLead: lead)
                }
                if let hudMessage {
                    Text(hudMessage)
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(SjelSurface.card, in: Capsule())
                        .shadow(radius: 6, y: 2)
                        .padding(.top, 10)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                        .allowsHitTesting(false)
                }
            }
            .animation(.smooth(duration: 0.2), value: hudMessage)

            if step.shots.count > 1 { filmstrip }
            if request.guided { groupActions }
            if let message = reviewLater?.message {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.primary)
            }
            shortcutFooter
        }
        .padding(SjelSpacing.l)
        .background(SjelSurface.canvas)
        .buttonStyle(.glass)
        .frame(minWidth: 820, idealWidth: 1140, minHeight: 580, idealHeight: 760)
        .focusable()
        .focusEffectDisabled()
        .focused($comparisonFocused)
        .onAppear { comparisonFocused = true }
        .onChange(of: previewWindow, initial: true) { _, window in
            previews.show(window, allowDownload: allowDownload)
        }
        .onDisappear { previews.stop(); hudTask?.cancel() }
        .onKeyPress(phases: .down, action: handleKey)
    }

    private var headerBar: some View {
        HStack(spacing: SjelSpacing.m) {
            Text(right == nil ? "Inspect Photo" : "Compare Shots").font(.title2.bold())
            if request.guided {
                Text("Group \(index + 1) of \(request.steps.count)")
                    .font(.callout.monospacedDigit())
                    .padding(.horizontal, SjelSpacing.s)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }
            if isComparingPair {
                let remaining = remainingChallengers
                SjelStatusPill(text: remaining == 0 ? "All shots checked" : "\(remaining) left to compare",
                               tint: remaining == 0 ? .green : .accentColor)
            }
            Spacer()
            ComparisonZoomControls(zoom: $zoom, hasFaces: hasDetectedFaces)
            if right != nil {
                Button("Swap", systemImage: "arrow.left.arrow.right") {
                    swapPanes()
                }
                .help("Swap left and right photos (X).")
            }
            if journal == nil {
                Button("Undo", systemImage: "arrow.uturn.backward") {
                    performUndo()
                }
                .disabled(!canUndo())
                .help("Undo last mark (⌘Z).")
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private var groupActions: some View {
        HStack(spacing: SjelSpacing.m) {
            Button("Previous Group", systemImage: "chevron.left") { move(to: index - 1) }
                .disabled(index == 0)
            Button("Skip Group", systemImage: "chevron.right") { move(to: index + 1) }
                .disabled(!hasNext)
                .help("Move to the next group without changing marks.")
            Spacer()
            Button(hasNext ? "Keep #\(leftNumber) Only & Next" : "Keep #\(leftNumber) Only & Finish") {
                guard reviewLater?.contains(left) != true else { return }
                update(left, .keep)
                if hasNext { move(to: index + 1) } else { dismiss() }
            }
            .buttonStyle(.glass)
            .disabled(reviewLater?.contains(left) == true)
            .help("Marks only #\(leftNumber) as Keep. Other shots stay unchanged.")

            if journal == nil, step.shots.count > 1 {
                let count = discardableRestCount
                let title = count > 0
                    ? (hasNext ? "Keep #\(leftNumber) & Discard \(count) →" : "Keep #\(leftNumber) & Discard \(count)")
                    : (hasNext ? "Finish Group →" : "Finish")
                Button(title, systemImage: "sparkles") {
                    keepLeadAndDiscardRest()
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut("k", modifiers: .shift)
                .disabled(reviewLater?.contains(left) == true)
                .help("Marks #\(leftNumber) as Keep and flags the remaining undecided shots as Discard? (⇧K). Already-kept and Review Later shots stay untouched.")
            }
        }
    }

    private var shortcutFooter: some View {
        let items: [ReviewShortcutItem] = if isComparingPair {
            [
                ReviewShortcutItem(key: "1", label: "Left better"),
                ReviewShortcutItem(key: "2", label: "Right better"),
                ReviewShortcutItem(key: "B", label: "Keep both"),
                ReviewShortcutItem(key: "←→", label: "Browse"),
                ReviewShortcutItem(key: "X", label: "Swap"),
                ReviewShortcutItem(key: "F", label: "Face zoom"),
                ReviewShortcutItem(key: "Z", label: "Detail zoom"),
                ReviewShortcutItem(key: "⇧K", label: "Keep best & discard rest"),
                ReviewShortcutItem(key: "⌘Z", label: "Undo"),
                ReviewShortcutItem(key: "Esc", label: "Done"),
            ]
        } else {
            (singleReview ? [ReviewShortcutItem(key: "↑↓←→", label: "Move")]
                + ReviewDecisionKey.legend(hasReviewLater: reviewLater != nil) : []) + [
                ReviewShortcutItem(key: "F", label: "Face zoom"),
                ReviewShortcutItem(key: "Z", label: "Detail zoom"),
                ReviewShortcutItem(key: "⌘Z", label: "Undo"),
                ReviewShortcutItem(key: "Esc", label: "Done"),
            ]
        }
        return ReviewShortcutLegend(items: items)
    }

    // MARK: - Tournament Actions

    private func pickLeftAsBetter() {
        guard let rightID = right else { return }
        guard reviewLater?.contains(rightID) != true else {
            showHUD("Right shot is in Review Later")
            return
        }
        lastAutoAdvance = nil
        var batch: [String: ReviewMark?] = [rightID: .discard]
        var nextMarks = currentMarks
        nextMarks[rightID] = .discard

        let next = step.nextChallenger(after: rightID, excluding: left, marks: nextMarks, queued: queuedIDs)
        if next == nil, reviewLater?.contains(left) != true {
            let prevState = (index, left, right)
            batch[left] = .keep
            updateBatch(batch)
            finishOrAdvance(message: "Kept #\(leftNumber)", fromState: prevState)
        } else {
            updateBatch(batch)
            self.right = next
            showHUD("Discarded #\(rightNumber ?? 0) · comparing next")
        }
    }

    private func pickRightAsBetter() {
        guard let rightID = right else { return }
        guard reviewLater?.contains(left) != true else {
            showHUD("Left shot is in Review Later")
            return
        }
        lastAutoAdvance = nil
        let promotedNum = rightNumber ?? 0
        let prevState = (index, left, right)
        var batch: [String: ReviewMark?] = [left: .discard]
        var nextMarks = currentMarks
        nextMarks[left] = .discard

        let newLead = rightID
        let next = step.nextChallenger(after: rightID, excluding: newLead, marks: nextMarks, queued: queuedIDs)
        if next == nil, reviewLater?.contains(newLead) != true {
            batch[newLead] = .keep
            updateBatch(batch)
            left = newLead
            finishOrAdvance(message: "Kept #\(promotedNum)", fromState: prevState)
        } else {
            updateBatch(batch)
            left = newLead
            self.right = next
            showHUD("#\(promotedNum) is new Best")
        }
    }

    private func keepBothAndAdvance() {
        guard let rightID = right else { return }
        lastAutoAdvance = nil
        let prevState = (index, left, right)
        var batch: [String: ReviewMark?] = [:]
        var nextMarks = currentMarks
        if reviewLater?.contains(left) != true {
            batch[left] = .keep
            nextMarks[left] = .keep
        }
        if reviewLater?.contains(rightID) != true {
            batch[rightID] = .keep
            nextMarks[rightID] = .keep
        }
        if !batch.isEmpty { updateBatch(batch) }
        if let next = step.nextChallenger(after: rightID, excluding: left, marks: nextMarks, queued: queuedIDs) {
            self.right = next
            showHUD("Kept both · comparing next")
        } else {
            finishOrAdvance(message: "Kept both", fromState: prevState)
        }
    }

    private func keepLeadAndDiscardRest() {
        guard reviewLater?.contains(left) != true else { return }
        lastAutoAdvance = nil
        let prevState = (index, left, right)
        let protected = queuedIDs.union(currentMarks.compactMap { $0.value == .keep ? $0.key : nil })
        let discards = step.discardCandidates(keeping: left, excluding: protected)
        var batch: [String: ReviewMark?] = [left: .keep]
        for id in discards { batch[id] = .discard }
        updateBatch(batch)
        finishOrAdvance(message: "Kept #\(leftNumber) · discarded \(discards.count)", fromState: prevState)
    }

    private func finishOrAdvance(message: String, fromState: (Int, String, String?)? = nil) {
        if request.guided && hasNext {
            move(to: index + 1)
            if let fromState {
                lastAutoAdvance = (fromIndex: fromState.0, left: fromState.1, right: fromState.2)
            }
            showHUD("\(message) → Group \(index + 1)")
        } else if request.guided {
            dismiss()
        } else {
            showHUD(message)
        }
    }

    private func performUndo() {
        guard journal == nil, canUndo() else { return }
        undoMark()
        if let prev = lastAutoAdvance {
            index = prev.fromIndex
            left = prev.left
            right = prev.right
            zoom.detail = false
            lastAutoAdvance = nil
            showHUD("Undid · back to Group \(prev.fromIndex + 1)")
        } else {
            if singleReview, let id = focusedID(),
               let previous = request.steps.firstIndex(where: { $0.shots[0].id == id }) {
                move(to: previous)
            }
            showHUD("Undid last mark")
        }
        comparisonFocused = true
    }

    private func stepChallenger(_ direction: Int) {
        guard let next = step.adjacentChallenger(from: right, direction: direction, excluding: left) else { return }
        right = next
    }

    private func swapPanes() {
        guard let currentRight = right else { return }
        let oldLeft = left
        left = currentRight
        right = oldLeft
    }

    private func move(to next: Int) {
        guard request.steps.indices.contains(next) else { return }
        let pair = request.steps[next].pair()
        index = next
        left = pair.left
        right = pair.right
        zoom.detail = false
        lastAutoAdvance = nil
        comparisonFocused = true
    }

    private func select(_ id: String, asLead: Bool) {
        lastAutoAdvance = nil
        if asLead {
            if right == id { right = left }
            left = id
        } else if let right {
            if left == id { left = right }
            self.right = id
        }
        comparisonFocused = true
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

    private func handleKey(_ event: KeyPress) -> KeyPress.Result {
        if event.modifiers.contains(.command), event.characters.lowercased() == "z" {
            performUndo()
            return .handled
        }
        guard event.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
        let key = event.characters.lowercased()
        if singleReview {
            switch event.key {
            case .leftArrow, .upArrow: browseSingle(index - 1)
            case .rightArrow, .downArrow: browseSingle(index + 1)
            default:
                if let decision = ReviewDecisionKey.parse(key, hasReviewLater: reviewLater != nil) {
                    decideSingle(decision)
                    return .handled
                }
                return handleComparisonKey(event)
            }
            return .handled
        }
        return handleComparisonKey(event)
    }

    private func browseSingle(_ target: Int) {
        guard request.steps.indices.contains(target) else { return }
        move(to: target)
        focus(left)
    }

    private func decideSingle(_ decision: ReviewDecisionKey) {
        let shot = step.shots[0]
        guard reviewLater?.contains(shot.id) != true else {
            showHUD("Remove from Review Later before changing its mark")
            return
        }
        let next = decision.next(in: request.steps.map { $0.shots[0].id }, after: index) {
            mark($0) != nil || reviewLater?.contains($0) == true
        }
        if let value = decision.mark {
            update(shot.id, value)
            showHUD("Marked \(value.title)")
        } else {
            deferShot(shot)
            guard reviewLater?.contains(shot.id) == true else { return }
            showHUD("Added to Review Later")
        }
        if let next { browseSingle(next) }
    }

    private func handleComparisonKey(_ event: KeyPress) -> KeyPress.Result {
        let key = event.characters.lowercased()
        switch event.key {
        case .leftArrow:
            if right != nil { stepChallenger(-1); return .handled }
            return .ignored
        case .rightArrow:
            if right != nil { stepChallenger(1); return .handled }
            return .ignored
        default:
            break
        }
        switch key {
        case "1":
            guard isComparingPair else { return .ignored }
            pickLeftAsBetter()
            return .handled
        case "2":
            guard isComparingPair else { return .ignored }
            pickRightAsBetter()
            return .handled
        case "b":
            guard isComparingPair else { return .ignored }
            keepBothAndAdvance()
            return .handled
        case "x":
            guard right != nil else { return .ignored }
            swapPanes()
            return .handled
        case "z":
            zoom.detail.toggle()
            return .handled
        case "f":
            guard step.shots.contains(where: { $0.signal?.primaryFaceRect != nil }) else { return .ignored }
            zoom.face.toggle()
            return .handled
        default:
            return .ignored
        }
    }

    // MARK: - Filmstrip

    private var filmstrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: SjelSpacing.s) {
                    ForEach(Array(step.shots.enumerated()), id: \.element.id) { idx, shot in
                        let isLeft = shot.id == left
                        let isRight = shot.id == right
                        let currentMark = mark(shot.id)
                        let isDiscarded = currentMark == .discard
                        Button {
                            // Clicking loads into the Challenger (right) pane so you don't accidentally
                            // lose your Current Best; Option-click puts it directly in the Left pane.
                            let asLead = NSEvent.modifierFlags.contains(.option)
                            select(shot.id, asLead: asLead)
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                if let preview = shot.preview {
                                    Image(decorative: preview, scale: 1)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 72, height: 54)
                                        .clipped()
                                        .opacity(isDiscarded && !isLeft && !isRight ? 0.42 : 1.0)
                                } else {
                                    Color.secondary.opacity(0.2)
                                        .frame(width: 72, height: 54)
                                }
                                if let badge = filmstripBadge(for: shot, mark: currentMark) {
                                    Text(badge.symbol)
                                        .font(.caption2.bold())
                                        .foregroundStyle(.primary)
                                        .padding(3)
                                        .background(SjelSurface.card, in: .circle)
                                        .overlay(Circle().strokeBorder(badge.color, lineWidth: 1))
                                        .padding(3)
                                }
                            }
                            .clipShape(.rect(cornerRadius: SjelRadius.inset))
                            .overlay(
                                RoundedRectangle(cornerRadius: SjelRadius.inset)
                                    .strokeBorder(
                                        isLeft ? Color.accentColor : (isRight ? Color.orange : .clear),
                                        lineWidth: 2.5
                                    )
                            )
                            .overlay(alignment: .bottomLeading) {
                                Text(isLeft ? "BEST \(idx + 1)" : isRight ? "VS \(idx + 1)" : "\(idx + 1)")
                                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                                    .padding(.horizontal, SjelSpacing.xs)
                                    .padding(.vertical, 1)
                                    .background(Color.black, in: .capsule)
                                    .foregroundStyle(.white)
                                    .padding(3)
                            }
                        }
                        .id(shot.id)
                        .buttonStyle(.glass)
                        .help("Click to compare on right · Option-click to set as Best on left")
                    }
                }
                .padding(.vertical, 2)
            }
            .onChange(of: right) { _, newRight in
                if let target = newRight ?? Optional(left) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .onChange(of: index) { _, _ in
                if let target = right ?? Optional(left) {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
        }
    }

    private func filmstripBadge(for shot: Shot, mark: ReviewMark?) -> (symbol: String, color: Color)? {
        if let journal { return journal.includes(shot.id) ? ("✓", .accentColor) : nil }
        if reviewLater?.contains(shot.id) == true { return ("◷", .accentColor) }
        switch mark {
        case .keep: return ("✓", .green)
        case .hold: return ("⏸", .orange)
        case .discard: return ("✕", .red)
        case .skip: return ("→", .secondary)
        case nil: return nil
        }
    }

    // MARK: - Comparison Pane

    private func paneHeader(shot: Shot, isLead: Bool) -> some View {
        let shotNum = (step.shots.firstIndex { $0.id == shot.id } ?? 0) + 1
        let isSuggested = step.keeper?.id == shot.id
        return HStack(spacing: SjelSpacing.s) {
            if right != nil {
                Text(isLead ? "CURRENT BEST" : "CHALLENGER")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background((isLead ? Color.accentColor : Color.orange).opacity(0.16), in: Capsule())
                    .foregroundStyle(.primary)
            }
            Text("#\(shotNum)")
                .font(.callout.weight(.semibold).monospacedDigit())
            Text(shot.captureLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(SjelText.secondary)
                .lineLimit(1)
            if isSuggested {
                Label("Suggested", systemImage: shot.favorite ? "heart.fill" : "sparkles")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .foregroundStyle(.primary)
            }
            if let currentMark = mark(shot.id) {
                markBadge(currentMark)
            }
            Spacer(minLength: 4)
            if !isLead && step.shots.count > 2 {
                HStack(spacing: SjelSpacing.xs) {
                    Button { stepChallenger(-1) } label: {
                        Image(systemName: "chevron.left")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help("Previous challenger (←)")
                    Button { stepChallenger(1) } label: {
                        Image(systemName: "chevron.right")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help("Next challenger (→)")
                }
            }
        }
    }

    private func markBadge(_ value: ReviewMark) -> some View {
        let color: Color = switch value {
        case .keep: .green
        case .hold: .orange
        case .discard: .red
        case .skip: .secondary
        }
        return SjelStatusPill(text: value.title, tint: color)
    }

    private func comparisonInsights(shot: Shot, other: Shot?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SjelSpacing.xs) {
                if let score = shot.signal?.score {
                    let display = score.displayScore
                    let delta = other.map { display - ($0.signal?.score.displayScore ?? display) } ?? 0
                    let suffix = delta == 0 ? "" : " (\(delta > 0 ? "+" : "")\(delta))"
                    SjelStatusPill(text: "Score \(display)\(suffix)", tint: delta > 0 ? .green : .secondary)
                }
                if shot.favorite { SjelStatusPill(text: "Favorite", systemImage: "heart.fill", tint: .accentColor) }
                if shot.isLensSmudged { SjelStatusPill(text: "Smudged lens", systemImage: "aqi.medium", tint: .orange) }
                if let other {
                    if other.width > 0, other.height > 0, shot.width * shot.height > other.width * other.height {
                        SjelStatusPill(text: "Higher res", tint: .accentColor)
                    }
                    if let face = shot.signal?.faceQuality, let otherFace = other.signal?.faceQuality, face - otherFace >= 0.12 {
                        SjelStatusPill(text: "Sharper face", tint: .green)
                    }
                    if shot.signal?.hasOpenEyes == true, other.blink {
                        SjelStatusPill(text: "Open eyes", systemImage: "eye", tint: .green)
                    }
                    if shot.blink {
                        SjelStatusPill(text: "Eyes closed?", systemImage: "eye.slash", tint: .orange)
                    } else if (shot.signal?.smileCount ?? 0) > (other.signal?.smileCount ?? 0) {
                        SjelStatusPill(text: "Smile", systemImage: "face.smiling", tint: .green)
                    }
                }
                Text(shot.kind.rawValue).font(.caption).foregroundStyle(SjelText.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func paneActions(shot: Shot, isLead: Bool) -> some View {
        if let journal {
            JournalPickButton(shot: shot, journal: journal)
        } else if isComparingPair {
            HStack(spacing: SjelSpacing.s) {
                if isLead {
                    Button {
                        pickLeftAsBetter()
                    } label: {
                        Label("Left is Better", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.glass)
                    .disabled(right.map { reviewLater?.contains($0) == true } ?? true)
                    .help("Keep left as Best, mark right as Discard?, and show the next challenger (1).")
                } else {
                    Button {
                        pickRightAsBetter()
                    } label: {
                        Label("Right is Better", systemImage: "arrow.left.circle.fill")
                    }
                    .buttonStyle(.glass)
                    .disabled(reviewLater?.contains(left) == true)
                    .help("Mark left as Discard?, promote right to Best, and show the next challenger (2).")

                    Button("Keep Both", systemImage: "plus.circle") {
                        keepBothAndAdvance()
                    }
                    .buttonStyle(.glass)
                    .help("Mark both shots as Keep and show the next challenger (B).")
                }

                Spacer(minLength: 4)

                Menu {
                    if reviewLater?.contains(shot.id) == true {
                        Text("In Review Later")
                    } else {
                        ForEach(ReviewMark.allCases) { option in
                            let selected = mark(shot.id) == option
                            Button(selected ? "✓ \(option.title)" : option.title) {
                                update(shot.id, selected ? nil : option)
                            }
                        }
                        if let reviewLater {
                            Divider()
                            Button("Keep for now (Review Later)", systemImage: "clock") {
                                deferShot(shot)
                            }
                            .disabled(!reviewLater.isReady)
                        }
                    }
                    if shot.kind != .video, onExtractReference != nil || onExportCutout != nil {
                        Divider()
                        if let onExportCutout {
                            Button("Cutout PNG…", systemImage: "scissors") {
                                dismiss()
                                onExportCutout(shot)
                            }
                        }
                        if let onExtractReference {
                            Button("Extract to Vault…", systemImage: "doc.text.viewfinder") {
                                dismiss()
                                onExtractReference(shot)
                            }
                        }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Manual marks, Review Later, Cutout, or Extract to Vault")
            }
        } else {
            HStack(spacing: SjelSpacing.s) {
                ReviewDecisionButtons(shot: shot, mark: mark(shot.id), reviewLater: reviewLater,
                                      update: { update(shot.id, $0) }, deferShot: deferShot)
                if shot.kind != .video, onExtractReference != nil || onExportCutout != nil {
                    Spacer(minLength: 4)
                    if let onExportCutout {
                        Button("Cutout PNG…", systemImage: "scissors") {
                            dismiss()
                            onExportCutout(shot)
                        }
                        .controlSize(.small)
                        .help("Isolate the foreground subject and export a transparent PNG.")
                    }
                    if let onExtractReference {
                        Button("Extract to Vault…", systemImage: "doc.text.viewfinder") {
                            dismiss()
                            onExtractReference(shot)
                        }
                        .controlSize(.small)
                        .help("Run Vision OCR and save a Markdown reference note to Resources/Inbox/.")
                    }
                }
            }
        }
    }
}

struct LargePreview<Item: ComparisonItem>: View {
    let shot: Item
    let previews: ComparisonPreviews
    let allowDownload: Bool
    @Binding var zoom: ComparisonZoom
    var paired = false
    var player: AVPlayer?
    var fallback: AVPlayer?
    var quarters = 0
    @Environment(\.displayScale) private var displayScale
    @State private var fullImage: CGImage?
    @State private var fetchingFull = false
    @State private var pinchBase: ComparisonZoom?
    @State private var viewport: CGSize = .zero

    private var preview: CGImage? { previews.images[shot.id] }
    private var loading: Bool { !previews.finished.contains(shot.id) || loadingMotion }
    @State private var motion: ReviewMotion?
    @State private var loadingMotion = true
    @State private var dragBase: ComparisonZoom?
    private var displayed: CGImage? { fullImage ?? preview ?? shot.preview }
    private var pixels: CGSize {
        let source: CGSize
        if let size = player?.currentItem?.presentationSize, size.width > 0, size.height > 0 {
            source = size
        } else if let image = displayed {
            source = CGSize(width: image.width, height: image.height)
        } else {
            return .zero
        }
        return quarters.isMultiple(of: 2) ? source : CGSize(width: source.height, height: source.width)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: SjelRadius.inset).fill(.quaternary)
            if !zoom.detail, let fallback {
                VideoPlayer(player: fallback)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !zoom.detail, case .video(let player)? = motion {
                VideoPlayer(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !zoom.detail, case .live(let livePhoto)? = motion {
                LivePhotoRepresentable(livePhoto: livePhoto)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if displayed != nil || player != nil {
                GeometryReader { geo in
                    let size = zoom.size(pixels: pixels, in: geo.size, displayScale: displayScale)
                    let origin = zoom.origin(image: size, in: geo.size, displayScale: displayScale,
                                             faceRect: shot.primaryFace)
                    Group {
                        if let player {
                            ComparisonVideo(player: player).allowsHitTesting(false)
                        } else if let image = displayed {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .interpolation(zoom.native ? .none : .high)
                        }
                    }
                        .frame(width: quarters.isMultiple(of: 2) ? size.width : size.height,
                               height: quarters.isMultiple(of: 2) ? size.height : size.width)
                        .rotationEffect(.degrees(Double(quarters * 90)))
                        .frame(width: size.width, height: size.height)
                        .offset(x: origin.x, y: origin.y)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture().onChanged { value in
                    if dragBase == nil { dragBase = zoom }
                    let size = zoom.size(pixels: pixels, in: viewport, displayScale: displayScale)
                    zoom.pan = (dragBase ?? zoom).dragged(value.translation, image: size)
                }.onEnded { _ in dragBase = nil }, isEnabled: zoom.detail)
            } else if !loading {
                Text("No preview available").foregroundStyle(SjelText.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack(spacing: SjelSpacing.xs) {
                if shot.kind == .live {
                    SjelStatusPill(text: "LIVE", systemImage: "livephoto")
                } else if shot.kind == .video {
                    SjelStatusPill(text: "VIDEO", systemImage: "video.fill")
                }
                if loading || fetchingFull { ProgressView().controlSize(.small) }
                if zoom.detail && !fetchingFull && fullImage == nil && player == nil {
                    SjelStatusPill(text: "Full size unavailable")
                } else if !loading, preview == nil, shot.preview != nil, player == nil, motion == nil, fullImage == nil {
                    SjelStatusPill(text: "Small preview only")
                }
            }
            .animation(.smooth(duration: 0.2), value: loading)
            .padding(SjelSpacing.s)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: SjelRadius.inset))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
        .simultaneousGesture(MagnifyGesture().onChanged { value in
            if pinchBase == nil { pinchBase = zoom }
            zoom = (pinchBase ?? zoom).pinched(value.magnification, pixels: pixels, in: viewport, displayScale: displayScale)
        }.onEnded { _ in pinchBase = nil })
        .task(id: zoom.detail) {
            if zoom.detail { fallback?.pause() }
            guard zoom.detail, !paired || fallback != nil else {
                fullImage = nil
                fetchingFull = false
                return
            }
            motion?.pause()
            fetchingFull = true
            let image = await shot.fullImage(allowDownload: allowDownload)
            guard !Task.isCancelled else { return }
            fullImage = image
            fetchingFull = false
        }
        .task(id: paired) {
            motion?.pause()
            motion = nil
            guard !paired else { loadingMotion = false; return }
            let loadedMotion = await shot.motion(allowDownload: allowDownload)
            if !Task.isCancelled {
                motion = loadedMotion
                loadingMotion = false
            }
        }
        .onDisappear { motion?.pause() }
    }

}

private struct LivePhotoRepresentable: NSViewRepresentable {
    let livePhoto: PHLivePhoto

    func makeNSView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        ReviewMotion.present(livePhoto, in: view)
        return view
    }

    func updateNSView(_ nsView: PHLivePhotoView, context: Context) {
        ReviewMotion.present(livePhoto, in: nsView)
    }
}
