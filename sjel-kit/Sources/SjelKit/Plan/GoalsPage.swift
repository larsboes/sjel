import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Goals for the iPhone and the Mac: up to three in focus with their next step, then the others by year.
/// The free board with pictures stays a page of the web app.
public struct GoalsPage: View {
    @State private var editing: Draft?
    @State private var stepFor: LifeGoal?
    @State private var planning: PlanTask?
    @State private var showsClosed = false
    @State private var looksBack = false
    let books: PlanBooks
    let hour: Int
    @Binding var chosen: String?
    /// When the calendar has time for a task, by its ID.
    let planned: [String: Date]
    /// Finds a free time for a task. Nil where the app cannot write into a calendar.
    let slots: ((PlanTask) -> AnyView)?

    private struct Draft: Identifiable { let id = UUID(); let draft: RecordDraft }

    public init(_ books: PlanBooks, hour: Int, chosen: Binding<String?> = .constant(nil), planned: [String: Date] = [:], slots: ((PlanTask) -> AnyView)? = nil) {
        (self.books, self.hour, _chosen, self.planned, self.slots) = (books, hour, chosen, planned, slots)
    }

    private var book: RecordBook { books.goals }

    public var body: some View {
        let goals = LifeGoals(book.records, tasks: books.tasks.records, pins: books.pins.records)
        SjelGroupPage(hour: hour) {
            if !goals.unanswered.isEmpty {
                Button { looksBack = true } label: {
                    SjelGroupRow("Look back at \(String(goals.ending))", detail: "\(sjelCount(goals.unanswered.count, "goal")) without an answer", systemImage: "sparkles")
                        .padding(.horizontal, SjelSpacing.l).padding(.vertical, SjelSpacing.s).sjelTileSurface()
                }
                .buttonStyle(SjelPress())
                .accessibilityIdentifier("sjel.goals.look-back")
            }
            if !goals.focus.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: SjelSpacing.l)], spacing: SjelSpacing.l) {
                    ForEach(goals.focus) { goal in
                        FocusCard(goal: goal, store: books.store, canEdit: books.tasks.isEditable, planned: goal.next.flatMap { planned[$0.id] }, plan: slots == nil ? nil : { planning = $0 }, finish: finish, addStep: { stepFor = goal }, open: { edit(goal) })
                            .contextMenu { menu(goal, goals) }
                    }
                }
            } else if book.isLoaded, !book.records.isEmpty {
                Text("Put up to three goals in focus. Their next step then stands here.").font(.callout).foregroundStyle(SjelText.secondary).padding(.horizontal, SjelSpacing.xs)
            }
            ForEach(goals.years) { year in SjelGroup(year.title) { ForEach(year.goals) { row($0, goals) } } }
            if !goals.closed.isEmpty {
                SjelGroup {
                    Button { withAnimation(.snappy) { showsClosed.toggle() } } label: {
                        HStack { Text("Reached and let go").fontWeight(.medium); Spacer(); Text("\(goals.closed.count)").foregroundStyle(SjelText.secondary); SjelFold(isOpen: showsClosed) }.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    if showsClosed { ForEach(goals.closed) { row($0, goals) } }
                }
            }
            if book.records.isEmpty {
                if book.isLoaded {
                    ContentUnavailableView { Label("What Counts This Year?", systemImage: "scope") } description: { Text("Write one goal. Three in focus are enough.") } actions: {
                        Button("New Goal") { create(goals) }.buttonStyle(.glassProminent).disabled(!book.isEditable)
                    }
                } else { ProgressView().frame(maxWidth: .infinity, minHeight: 200) }
            }
        }
        .animation(.smooth, value: goals)
        .refreshable { await refresh() }
        .safeAreaBar(edge: .bottom) {
            Group { if books.tasks.last != nil || books.tasks.problem != nil { RecordBookBar(books.tasks) } else { RecordBookBar(book) } }.frame(maxWidth: 720)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button("New Goal", systemImage: "plus") { create(goals) }.disabled(!book.isEditable).accessibilityIdentifier("sjel.goals.new") }
        }
        .sheet(item: $editing) { item in
            NavigationStack {
                RecordForm(item.draft, book: book, first: ["focus", "area", "by", "why", "done_when"], hidden: ["cover", "pins", "links"], noun: "Goal", hour: hour)
            }
            #if os(macOS)
            .frame(minWidth: 460, minHeight: 560)
            #endif
        }
        .sheet(item: $stepFor) { StepSheet(goal: $0, book: books.tasks) }
        .sheet(item: $planning) { slots?($0) }
        .sheet(isPresented: $looksBack) { LookBack(books: books, hour: hour) }
        .task { await open() }
        .onChange(of: chosen, initial: true) { openChosen(goals) }
        .onChange(of: book.records) { openChosen(goals) }
        .navigationTitle("Goals")
    }

    private func open() async {
        await book.open()
        await books.tasks.open()
        await books.pins.open()
    }
    private func refresh() async {
        await book.refresh()
        await books.tasks.refresh()
        await books.pins.refresh()
    }
    private func openChosen(_ goals: LifeGoals) {
        guard let id = chosen, let record = book.record(id) else { return }
        (editing, chosen) = (Draft(draft: RecordDraft(.goals, record: record)), nil)
    }
    private func edit(_ goal: LifeGoal) { editing = Draft(draft: RecordDraft(.goals, record: goal.record)) }
    private func create(_ goals: LifeGoals) { editing = Draft(draft: RecordDraft(.goals, values: ["by": .text(String(goals.coming))])) }
    private func finish(_ task: PlanTask) {
        book.dismiss()
        Task { await books.tasks.move(task, to: .done) }
    }

    private func row(_ goal: LifeGoal, _ goals: LifeGoals) -> some View {
        let state = goal.state == .done ? "Reached" : goal.state == .dropped ? "Let go" : goal.next?.title
        return Button { edit(goal) } label: {
            SjelGroupRow(goal.title, detail: [goal.area.capitalized, state ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), systemImage: goal.state == .done ? "checkmark.circle" : "scope")
        }
        .buttonStyle(.plain)
        .contextMenu { menu(goal, goals) }
        .accessibilityIdentifier("sjel.goals.goal")
    }

    @ViewBuilder private func menu(_ goal: LifeGoal, _ goals: LifeGoals) -> some View {
        if goal.state == .open {
            Button(goal.isInFocus ? "Take Out of Focus" : "Put in Focus", systemImage: goal.isInFocus ? "scope" : "target") {
                books.tasks.dismiss()
                Task { await book.focus(goal, !goal.isInFocus, others: goals.focus.count) }
            }
            Button("Add a Step…", systemImage: "plus.circle") { stepFor = goal }
            Button("Reached", systemImage: "checkmark") { close(goal, .done) }
            Button("Let Go", systemImage: "leaf") { close(goal, .dropped) }
        } else { Button("Open Again", systemImage: "arrow.uturn.backward") { close(goal, .open) } }
        Button("Edit…", systemImage: "pencil") { edit(goal) }
    }
    private func close(_ goal: LifeGoal, _ state: LifeGoal.State) {
        books.tasks.dismiss()
        Task { await book.close(goal, as: state) }
    }
}

/// One goal in focus: its picture or a calm field, its name and the next step with a circle.
private struct FocusCard: View {
    @Environment(\.colorScheme) private var scheme
    let goal: LifeGoal
    let store: RecordStore?
    let canEdit: Bool
    let planned: Date?
    let plan: ((PlanTask) -> Void)?
    let finish: (PlanTask) -> Void
    let addStep: () -> Void
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: open) {
                ZStack(alignment: .bottomLeading) {
                    BoardPicture(id: goal.picture, store: store).frame(height: goal.picture == nil ? 104 : 168).clipped()
                    LinearGradient(colors: [.clear, .black.opacity(0.62)], startPoint: .center, endPoint: .bottom).opacity(goal.picture == nil ? 0 : 1)
                    VStack(alignment: .leading, spacing: 2) {
                        let line = [goal.area.capitalized, goal.by.map { "until \($0)" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                        if !line.isEmpty { Text(line).font(.footnote.weight(.medium)).opacity(0.85) }
                        Text(goal.title).font(.title2.weight(.semibold)).multilineTextAlignment(.leading)
                    }
                    .foregroundStyle(goal.picture == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.white))
                    .padding(SjelSpacing.l)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("sjel.goals.focus")
            HStack(spacing: SjelSpacing.m) {
                if let next = goal.next {
                    Button { finish(next) } label: { Image(systemName: next.state == .doing ? "circle.lefthalf.filled" : "circle").font(.title3).foregroundStyle(next.state == .doing ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(SjelText.secondary)) }
                        .buttonStyle(SjelPress()).disabled(!canEdit).accessibilityLabel("Finish \(next.title)").accessibilityIdentifier("sjel.goals.finish")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(next.title).lineLimit(2)
                        let more = [next.project, planned.map { "Planned \(PlanDate.label($0, now: .now)), \(PlanDate.text(time: $0))" } ?? ""].filter { !$0.isEmpty }
                        if !more.isEmpty { Text(more.joined(separator: " · ")).font(.footnote).foregroundStyle(SjelText.secondary).lineLimit(2) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    if planned == nil, let plan {
                        Button { plan(next) } label: { Image(systemName: "calendar.badge.plus").font(.title3).frame(width: 44, height: 44).contentShape(.rect) }
                            .buttonStyle(SjelPress()).foregroundStyle(Color.accentColor).help("Find Free Time")
                            .accessibilityLabel("Find free time for \(next.title)").accessibilityIdentifier("sjel.goals.plan")
                    }
                } else {
                    Button("Add the next step", systemImage: "plus.circle", action: addStep).buttonStyle(.plain).foregroundStyle(Color.accentColor).disabled(!canEdit)
                    Spacer(minLength: 0)
                }
                if goal.stepCount > 1 {
                    Gauge(value: Double(goal.doneCount), in: 0...Double(goal.stepCount)) { Text("Steps") } currentValueLabel: { Text("\(goal.doneCount)/\(goal.stepCount)").font(.caption2.monospacedDigit()) }
                        .gaugeStyle(.accessoryCircularCapacity).tint(.accentColor).scaleEffect(0.62).frame(width: 36, height: 36)
                        .accessibilityLabel("\(goal.doneCount) of \(goal.stepCount) steps done")
                }
            }
            .padding(.horizontal, SjelSpacing.l).padding(.vertical, SjelSpacing.m)
            .frame(minHeight: 68)
        }
        // Cards beside each other share the height of the tallest one.
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(.rect(cornerRadius: SjelRadius.tile, style: .continuous))
        .sjelTileSurface()
    }
}

/// A picture of the board from the homelab, kept on the device. Without one it is a calm field.
struct BoardPicture: View {
    let id: String?
    let store: RecordStore?
    @State private var image: Image?

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.accentColor.opacity(0.28), Color.accentColor.opacity(0.06)], startPoint: .topTrailing, endPoint: .bottomLeading)
            if let image { Color.clear.overlay { image.resizable().scaledToFill() }.clipped().transition(.opacity) }
        }
        .accessibilityHidden(true)
        .task(id: id) {
            guard let id, let data = await store?.picture(id) else { return image = nil }
            #if canImport(UIKit)
            let found = UIImage(data: data).map(Image.init(uiImage:))
            #else
            let found = NSImage(data: data).map(Image.init(nsImage:))
            #endif
            withAnimation(.smooth) { image = found }
        }
    }
}

/// One line for the next step of a goal. It reads a day like every other capture field.
private struct StepSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var kind = PlanCapture.Kind.task
    let goal: LifeGoal
    let book: RecordBook

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.m) {
            Text("Next step for \(goal.title)").font(.headline).padding(.horizontal, SjelSpacing.xs)
            CaptureBar(text: $text, kind: $kind, kinds: [.task], startsFocused: true) { capture, kind in
                var values = capture.values(kind)
                values["goal"] = .text(goal.id)
                guard await book.add(name: capture.recordName, values: values, done: "Step saved: \(capture.recordName)") else { return false }
                dismiss()
                return true
            }
        }
        .padding(SjelSpacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #if os(macOS)
        .frame(width: 460, height: 130)
        .onExitCommand { dismiss() }
        #else
        .presentationDetents([.height(170)])
        #endif
    }
}

/// The end of a year: each open goal gets one answer. Nothing closes by itself.
private struct LookBack: View {
    @Environment(\.dismiss) private var dismiss
    let books: PlanBooks
    let hour: Int

    var body: some View {
        let goals = LifeGoals(books.goals.records, tasks: books.tasks.records, pins: books.pins.records)
        NavigationStack {
            SjelGroupPage(hour: hour) {
                if goals.unanswered.isEmpty {
                    ContentUnavailableView("All Answered", systemImage: "sparkles", description: Text("\(goals.closed.count { $0.state == .done && $0.by == goals.ending }) reached in \(String(goals.ending))."))
                }
                ForEach(goals.unanswered) { goal in
                    SjelGroup {
                        VStack(alignment: .leading, spacing: SjelSpacing.m) {
                            VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                                Text(goal.title).font(.title3.weight(.semibold))
                                Text([goal.doneWhen.isEmpty ? goal.why : goal.doneWhen, "\(goal.doneCount) of \(goal.stepCount) steps done"].filter { !$0.isEmpty }.joined(separator: "\n"))
                                    .font(.callout).foregroundStyle(SjelText.secondary)
                            }
                            GlassEffectContainer {
                                HStack(spacing: SjelSpacing.s) {
                                    Button("Reached") { Task { await books.goals.close(goal, as: .done) } }.buttonStyle(.glassProminent)
                                    Button("Keep for \(String(goals.ending + 1))") {
                                        Task { await books.goals.save(goal.record, values: ["by": .text(String(goals.ending + 1))], done: "Until \(goals.ending + 1): \(goal.title)") }
                                    }
                                    .buttonStyle(.glass)
                                    Button("Let Go") { Task { await books.goals.close(goal, as: .dropped) } }.buttonStyle(.glass)
                                }
                            }
                            .disabled(!books.goals.isEditable)
                        }
                        .padding(.vertical, SjelSpacing.s)
                    }
                }
            }
            .animation(.smooth, value: goals)
            .safeAreaBar(edge: .bottom) { RecordBookBar(books.goals) }
            .navigationTitle("Look Back at \(String(goals.ending))")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 520)
        #endif
    }
}
