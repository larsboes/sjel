import SjelKit
import SwiftUI

/// The tray: what Sjel thinks each photo is, grouped by kind. The check mark says what one tap saves.
struct CaptureReviewView: View {
    private enum Sheet: Identifiable {
        case place(Set<UUID>)
        case existing(UUID)
        case split(UUID)
        var id: String {
            switch self {
            case .place(let ids): "place\(ids.hashValue)"
            case .existing(let id): "existing\(id)"
            case .split(let id): "split\(id)"
            }
        }
    }

    @Environment(Vault.self) private var vault
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    let tray: CaptureTray
    @State private var selection: Set<UUID> = []
    @State private var isSelecting = false
    @State private var opened: UUID?
    @State private var sheet: Sheet?
    @State private var deleting: Set<UUID> = []
    @State private var derived = Derived()

    private struct Derived {
        var groups: [CapturePlan.Group] = []
        var draftsByID: [UUID: CaptureDraft] = [:]
        var questionsByID: [UUID: DuplicateQuestion] = [:]
        var readyIDs: Set<UUID> = []
        var savableIDs: Set<UUID> = []
    }

    private func recomputeDerived() {
        let drafts = tray.drafts
        let groups = CapturePlan.groups(drafts)
        var draftsByID: [UUID: CaptureDraft] = Dictionary(minimumCapacity: drafts.count)
        var questionsByID: [UUID: DuplicateQuestion] = [:]
        var readyIDs: Set<UUID> = []
        var savableIDs: Set<UUID> = []
        for draft in drafts {
            draftsByID[draft.id] = draft
            let q = tray.question(for: draft)
            if let q { questionsByID[draft.id] = q }
            if draft.isReady && q == nil { readyIDs.insert(draft.id) }
            if draft.recognition != nil && !draft.isSaving { savableIDs.insert(draft.id) }
        }
        derived = Derived(
            groups: groups,
            draftsByID: draftsByID,
            questionsByID: questionsByID,
            readyIDs: readyIDs,
            savableIDs: savableIDs
        )
    }

    var body: some View {
        List(selection: $selection) {
            if let notice = tray.notice {
                Section {
                    noticeRow(notice)
                    if tray.drafts.isEmpty { Button("Take More Photos") { dismiss() } }
                }
            }
            if !tray.drafts.isEmpty, !isSelecting { Section { placeRow } }
            ForEach(derived.groups) { group in
                Section {
                    ForEach(group.ids, id: \.self) { id in
                        if let draft = derived.draftsByID[id] { row(draft) }
                    }
                } header: {
                    Label("\(group.title) (\(group.ids.count))", systemImage: group.symbol)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(SjelSurface.canvas)
        .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
        .overlay {
            if tray.drafts.isEmpty, tray.notice == nil {
                ContentUnavailableView("No Photos", systemImage: "tray", description: Text("Photos that you take wait here until you save them."))
            }
        }
        .safeAreaInset(edge: .bottom) { if !tray.drafts.isEmpty || tray.saving != nil { bar } }
        .navigationTitle(isSelecting ? "\(selection.count) Selected" : "Review")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .navigationDestination(item: $opened) { CaptureDraftEditor(tray: tray, id: $0) }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .place(let ids):
                PlacePicker(tray: tray, ids: ids)
            case .existing(let id):
                ExistingItemPicker(items: tray.items.map(\.name)) { name in tray.update(id) { $0.answer = .existing(name); $0.isChecked = true } }
            case .split(let id):
                ShelfSplitView(tray: tray, id: id)
            }
        }
        .confirmationDialog("Delete \(sjelCount(deleting.count, "photo"))?", isPresented: Binding { !deleting.isEmpty } set: { if !$0 { deleting = [] } },
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                tray.delete(deleting)
                deleting = []
                endSelection()
            }
        } message: {
            Text("They are only in this tray, not in Photos or the vault.")
        }
        .onAppear { recomputeDerived() }
        .onChange(of: tray.drafts) { _, drafts in
            recomputeDerived()
            if drafts.isEmpty { endSelection() }
        }
        .onChange(of: tray.items) { _, _ in recomputeDerived() }
    }

    private func endSelection() {
        isSelecting = false
        selection = []
    }

    // MARK: Rows

    private func noticeRow(_ notice: CaptureTray.Notice) -> some View {
        Label {
            Text(notice.text).font(.subheadline)
        } icon: {
            Image(systemName: notice.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(notice.isProblem ? .orange : .green)
        }
        .accessibilityIdentifier("capture.notice")
        .selectionDisabled()
    }

    /// One choice for the whole tray. The last choice is offered, never applied by itself.
    private var placeRow: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            SjelRow("Room and shelf", detail: tray.lastPlace.isEmpty ? "Choose once for all photos." : "Last time: \(tray.lastPlace.title)", systemImage: "mappin.and.ellipse")
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                if !tray.lastPlace.isEmpty {
                    Button("Use for All") { tray.setPlace(tray.lastPlace, on: allIDs) }.accessibilityIdentifier("capture.place.last")
                }
                Button("Choose…") { sheet = .place(allIDs) }.accessibilityIdentifier("capture.place.choose")
            }
            .buttonStyle(.glass)
        }
        .selectionDisabled()
    }

    private var allIDs: Set<UUID> { Set(tray.drafts.map(\.id)) }

    private func row(_ draft: CaptureDraft) -> some View {
        let question = derived.questionsByID[draft.id]
        let isReady = derived.readyIDs.contains(draft.id)
        return CaptureDraftRow(
            draft: draft, store: tray.store, place: tray.placeTitle(of: draft), question: question, isReady: isReady,
            isSelecting: isSelecting,
            open: { opened = draft.id },
            toggle: { ready in tray.update(draft.id) { $0.isChecked = ready } },
            answer: { answer(draft, question: question, joins: $0) },
            split: { sheet = .split(draft.id) }
        )
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = [draft.id] }.tint(.red)
        }
        .contextMenu {
            Picker("Kind", selection: Binding { draft.kind } set: { kind in tray.update(draft.id) { $0.choose(kind) } }) {
                ForEach(CaptureKind.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            Button("Room and Shelf…", systemImage: "mappin.and.ellipse") { sheet = .place([draft.id]) }
            Button("Add to Existing Item…", systemImage: "arrow.triangle.merge") { sheet = .existing(draft.id) }
            if draft.kind != .document { Button("Split into Items…", systemImage: "square.split.2x2") { sheet = .split(draft.id) } }
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = [draft.id] }
        }
    }

    private func answer(_ draft: CaptureDraft, question: DuplicateQuestion?, joins: Bool) {
        switch question {
        case .row(let other, _) where joins: tray.merge([other, draft.id])
        case .item(let name, _) where joins: tray.update(draft.id) { $0.answer = .existing(name); $0.isChecked = true }
        default: tray.update(draft.id) { $0.answer = .new; $0.isChecked = true }
        }
    }

    // MARK: Bars

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if isSelecting {
                Button("Done", action: endSelection)
            } else if !tray.drafts.isEmpty {
                Menu("More", systemImage: "ellipsis") {
                    Button("Select Photos", systemImage: "checkmark.circle") { isSelecting = true }
                    Toggle("Cut Out Background", systemImage: "person.and.background.dotted", isOn: Binding { tray.cutsOutBackground } set: { tray.cutsOutBackground = $0 })
                }
                .accessibilityIdentifier("capture.more")
            }
        }
    }

    @ViewBuilder private var bar: some View {
        GlassEffectContainer {
            Group {
                if let saving = tray.saving {
                    ProgressView(value: Double(saving.done), total: Double(saving.total)) {
                        Text("Saving \(min(saving.done + 1, saving.total)) of \(saving.total)…").font(.subheadline)
                    }
                    .padding(SjelSpacing.l)
                    .glassEffect(.regular, in: .rect(cornerRadius: SjelRadius.card))
                } else if isSelecting {
                    selectionBar
                } else {
                    saveBar
                }
            }
            .padding(.horizontal, SjelSpacing.l)
            .padding(.bottom, SjelSpacing.s)
            // Like a system bar, it must not cover the photos.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: SjelSpacing.s) {
            action("Merge", "arrow.triangle.merge") {
                tray.merge(selection)
                endSelection()
            }
            .disabled(selection.count < 2)
            action("Room and shelf", "mappin.and.ellipse") { sheet = .place(selection) }
            Menu {
                ForEach(CaptureKind.allCases) { kind in
                    Button(kind.title, systemImage: kind.symbol) {
                        for id in selection { tray.update(id) { $0.choose(kind) } }
                        endSelection()
                    }
                }
            } label: { icon("tag") }
                .accessibilityLabel("Kind")
            action("Delete", "trash") { deleting = selection }
        }
        .disabled(selection.isEmpty)
    }

    private func action(_ title: String, _ symbol: String, run: @escaping () -> Void) -> some View {
        Button(action: run) { icon(symbol) }.accessibilityLabel(title)
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.title3).frame(maxWidth: .infinity, minHeight: 50).contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var saveBar: some View {
        let ready = derived.readyIDs, all = derived.savableIDs
        return HStack(spacing: SjelSpacing.s) {
            if ready.isEmpty || ready == all {
                Button { save(all) } label: { barLabel(all.isEmpty ? "Looking at the Photos…" : "Save \(all.count == 1 ? "" : "All ")\(all.count)") }
                    .buttonStyle(.sjelProminent).accessibilityIdentifier("capture.save")
            } else {
                Button { save(all) } label: { barLabel("Save All \(all.count)") }
                    .buttonStyle(.glass).accessibilityIdentifier("capture.saveAll")
                Button { save(ready) } label: { barLabel("Save \(ready.count) Ready") }
                    .buttonStyle(.sjelProminent).accessibilityIdentifier("capture.save")
            }
        }
        .controlSize(.large)
        .disabled(all.isEmpty)
    }

    private func barLabel(_ text: String) -> some View {
        Text(text).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity)
    }

    private func save(_ ids: Set<UUID>) { Task { await tray.save(ids, to: vault.root, gear: vault.gear) } }
}

/// One thing in the tray.
private struct CaptureDraftRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let draft: CaptureDraft
    let store: CaptureDraftStore
    let place: String
    let question: DuplicateQuestion?
    let isReady: Bool
    let isSelecting: Bool
    let open: () -> Void
    let toggle: (Bool) -> Void
    let answer: (_ joins: Bool) -> Void
    let split: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            HStack(alignment: .top, spacing: SjelSpacing.m) {
                if isSelecting { summary } else {
                    Button(action: open) { summary }.buttonStyle(.plain).accessibilityHint("Opens the details")
                    check
                }
            }
            if !isSelecting { actions }
        }
        .opacity(draft.isSaving ? 0.5 : 1)
        .padding(.vertical, SjelSpacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.row")
    }

    private var summary: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: SjelSpacing.s))
            : AnyLayout(HStackLayout(alignment: .top, spacing: SjelSpacing.m))
        return layout {
            DraftPhoto(file: draft.leadFile, store: store, pixels: 260)
                .frame(width: 72, height: 72)
                .background(SjelSurface.inset)
                .clipShape(.rect(cornerRadius: SjelRadius.inset))
                .overlay(alignment: .bottomTrailing) {
                    if draft.photos.count > 1 {
                        Text("\(draft.photos.count)").font(.caption.weight(.bold)).dynamicTypeSize(...DynamicTypeSize.large)
                            .padding(.horizontal, 6).padding(.vertical, 1).background(.regularMaterial, in: .capsule).padding(3)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.recognition == nil && draft.name.isEmpty ? "Looking at the photo…" : draft.shownName).font(.headline)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(SjelText.secondary) }
                if let state { Text(state).font(.footnote).foregroundStyle(draft.problem == nil ? AnyShapeStyle(SjelText.secondary) : AnyShapeStyle(.red)) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(draft.kind.title): \(draft.shownName). \(detail). \(state ?? "")\(draft.photos.count > 1 ? " \(draft.photos.count) photos." : "")")
    }

    private var detail: String {
        let category = [.item, .shelf].contains(draft.kind) && draft.category != "other" ? draft.category.capitalized : ""
        return [category, draft.brand, place, draft.barcode].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var state: String? {
        if let problem = draft.problem { return "Not saved: \(problem)" }
        guard let found = draft.recognition else { return nil }
        if case .existing(let name) = draft.answer { return "Goes into “\(name)”" }
        if let question {
            return switch question {
            case .item(let name, .sameCode): "“\(name)” has the same code"
            case .item(let name, .sameName): "“\(name)” is already in your items"
            case .item(let name, .similarName): "Could be “\(name)”"
            case .row(_, let name): "Could be the same as “\(name)” above"
            }
        }
        if draft.nothingRecognized { return "Nothing recognized. You can still save it." }
        if draft.kind == .shelf, !found.parts.isEmpty { return "Possibly \(found.parts.count) items" }
        if draft.kind == .document { return "Goes to the document inbox" }
        if isReady { return nil }
        return draft.name.isEmpty ? "No name found, so it has the date" : "A guess. Check the name."
    }

    @ViewBuilder private var check: some View {
        if draft.recognition == nil || draft.isSaving {
            ProgressView().frame(minWidth: 44, minHeight: 44).accessibilityLabel(draft.isSaving ? "Saving" : "Looking")
        } else if question == nil {
            Button { toggle(!isReady) } label: {
                Image(systemName: isReady ? "checkmark.circle.fill" : "circle").font(.title2)
                    .foregroundStyle(isReady ? AnyShapeStyle(.tint) : AnyShapeStyle(SjelText.secondary))
                    .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ready to save")
            .accessibilityValue(isReady ? "On" : "Off")
            .accessibilityAddTraits(.isToggle)
        }
    }

    @ViewBuilder private var actions: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: SjelSpacing.s)) : AnyLayout(HStackLayout(spacing: SjelSpacing.s))
        if let question, !draft.isSaving {
            layout {
                switch question {
                case .item:
                    Button("Add to Existing Item") { answer(true) }
                    Button("New Item") { answer(false) }
                case .row:
                    Button("Merge") { answer(true) }
                    Button("Keep Both") { answer(false) }
                }
            }
            .buttonStyle(.glass).font(.subheadline)
        } else if draft.kind == .shelf, draft.recognition?.parts.isEmpty == false, !draft.isSaving {
            Button("Split into Items…", action: split).buttonStyle(.glass).font(.subheadline)
        }
    }
}
