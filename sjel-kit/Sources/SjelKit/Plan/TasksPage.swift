import SwiftUI

/// Tasks and ideas on one page, for the iPhone and the Mac: what counts now first, the rest folded.
public struct TasksPage: View {
    @State private var search = ""
    @State private var project: String?
    @State private var text = ""
    @State private var kind = PlanCapture.Kind.task
    @State private var opened: Set<Folded> = []
    @State private var editing: SharedRecord?
    @State private var planning: PlanTask?
    let book: RecordBook
    let goals: [SharedRecord]
    let hour: Int
    /// The task that a link names. It opens once.
    @Binding var chosen: String?
    let note: (String) throws -> Void
    /// Shows the free time for a task. Nil hides the command.
    let slots: ((PlanTask) -> AnyView)?
    /// Tasks that another place owns, such as the notes of a project.
    let extra: AnyView?

    private enum Folded: Hashable { case later, ideas, closed }

    /// - Parameter note: writes a line that is no task into the vault.
    public init(_ book: RecordBook, goals: [SharedRecord] = [], hour: Int, chosen: Binding<String?> = .constant(nil), note: @escaping (String) throws -> Void, slots: ((PlanTask) -> AnyView)? = nil, extra: AnyView? = nil) {
        (self.book, self.goals, self.hour, _chosen, self.note, self.slots, self.extra) = (book, goals, hour, chosen, note, slots, extra)
    }

    public var body: some View {
        let now = Date.now
        let lists = TaskLists(book.records, now: now, search: search, project: project)
        let projects = TaskLists.projects(book.records)
        SjelForm(hour: hour) {
            if !lists.now.isEmpty { Section("Now") { rows(lists.now, now) } }
            if !lists.next.isEmpty { Section("Next") { rows(lists.next, now) } }
            if lists.now.isEmpty, lists.next.isEmpty { Section { quiet(lists) } }
            if search.isEmpty, project == nil, let extra { extra }
            folded("Later", .later, lists.later, now)
            folded("Ideas", .ideas, lists.ideas, now)
            folded("Done", .closed, Array(lists.closed.prefix(50)), now, count: lists.closed.count)
            if let state { Section {} footer: { Text(state).font(.footnote).foregroundStyle(SjelText.secondary) } }
        }
        .animation(.smooth, value: lists)
        .searchable(text: $search, prompt: "Tasks and ideas")
        .refreshable { await book.refresh() }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: SjelSpacing.xs) {
                RecordBookBar(book)
                if book.isEditable { CaptureBar(text: $text, kind: $kind, save: save).padding(.horizontal, SjelSpacing.l).padding(.bottom, SjelSpacing.s) }
            }
            .frame(maxWidth: 720)
        }
        .sheet(item: $editing) { record in
            NavigationStack {
                RecordForm(RecordDraft(.tasks, record: record), book: book, first: ["status", "priority", "due", "remind_at", "minutes", "project", "goal"],
                           hidden: ["closed_on"], noun: PlanTask(record)?.state == .idea ? "Idea" : "Task", hour: hour, options: [.goals: goals])
            }
            #if os(macOS)
            .frame(minWidth: 460, minHeight: 560)
            #endif
        }
        .sheet(item: $planning) { task in slots?(task) }
        .task { await book.open() }
        .onChange(of: chosen, initial: true) { openChosen() }
        .onChange(of: book.records) { openChosen() }
        .toolbar {
            if projects.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Project", selection: $project) {
                            Text("All Projects").tag(String?.none)
                            ForEach(projects, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label(project ?? "All Projects", systemImage: project == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                    .accessibilityIdentifier("sjel.tasks.filter")
                }
            }
        }
        .navigationTitle(project ?? "Tasks")
    }

    private func openChosen() {
        guard let id = chosen, let record = book.record(id) else { return }
        (editing, chosen) = (record, nil)
    }

    private func save(_ capture: PlanCapture, _ kind: PlanCapture.Kind) async -> Bool {
        if kind == .note { return (try? note(text)) != nil }
        return await book.capture(capture, as: kind)
    }

    @ViewBuilder private func quiet(_ lists: TaskLists) -> some View {
        if !book.isLoaded { ProgressView().frame(maxWidth: .infinity) } else {
            Text(search.isEmpty ? lists.isEmpty ? "No tasks yet" : "Nothing waits for you" : "Nothing found").foregroundStyle(SjelText.secondary)
        }
    }

    /// Says only what is not as usual.
    private var state: String? {
        [book.waiting > 0 ? "\(sjelCount(book.waiting, "change")) waiting for a connection" : nil, book.isOffline ? "Offline. This is the copy on this device." : nil]
            .compactMap(\.self).joined(separator: "\n").nonEmpty
    }

    @ViewBuilder private func folded(_ title: String, _ id: Folded, _ tasks: [PlanTask], _ now: Date, count: Int? = nil) -> some View {
        if !tasks.isEmpty {
            Section {
                DisclosureGroup(isExpanded: Binding(get: { opened.contains(id) || !search.isEmpty }, set: { if $0 { opened.insert(id) } else { opened.remove(id) } })) {
                    rows(tasks, now)
                } label: {
                    LabeledContent(title, value: "\(count ?? tasks.count)").font(.body.weight(.medium))
                }
                .accessibilityIdentifier("sjel.tasks.\(title.lowercased())")
            }
        }
    }

    private func rows(_ tasks: [PlanTask], _ now: Date) -> some View {
        ForEach(tasks) { task in
            TaskRow(task: task, now: now, isSaving: book.saving.contains(task.id), canEdit: book.isEditable, move: { move(task, $0) }, open: { editing = task.record })
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if task.state.isActive { Button("Tomorrow", systemImage: "sunrise") { postpone(task, 1) }.tint(.accentColor) }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if slots != nil, task.state.isActive { Button("Plan", systemImage: "calendar.badge.plus") { planning = task }.tint(.accentColor) }
                    if task.state != .idea { Button("Idea", systemImage: "lightbulb") { move(task, .idea) }.tint(.gray) }
                }
                .contextMenu { commands(task) }
        }
    }

    @ViewBuilder private func commands(_ task: PlanTask) -> some View {
        if book.isEditable {
            if task.state.isActive {
                if task.state == .open { Button("Start", systemImage: "play") { move(task, .doing) } }
                Button("Tomorrow", systemImage: "sunrise") { postpone(task, 1) }
                Button("Next Week", systemImage: "calendar") { postpone(task, 7) }
                if slots != nil { Button("Find Free Time…", systemImage: "calendar.badge.plus") { planning = task } }
                Button("Make an Idea", systemImage: "lightbulb") { move(task, .idea) }
                Button("Cancel Task", systemImage: "xmark.circle") { move(task, .cancelled) }
            } else {
                Button(task.state == .idea ? "Make a Task" : "Open Again", systemImage: task.state == .idea ? "checkmark.circle" : "arrow.uturn.backward") { move(task, .open) }
            }
            Divider()
            Button("Edit…", systemImage: "pencil") { editing = task.record }
        }
        if let link = task.link { Link(destination: link) { Label("Open Link", systemImage: "link") } }
    }

    private func move(_ task: PlanTask, _ state: PlanTask.State) { Task { await book.move(task, to: state) } }
    private func postpone(_ task: PlanTask, _ days: Int) {
        let today = Calendar.current.startOfDay(for: .now)
        Task { await book.postpone(task, to: Calendar.current.date(byAdding: .day, value: days, to: today)!) }
    }
}

struct TaskRow: View {
    let task: PlanTask
    let now: Date
    let isSaving: Bool
    let canEdit: Bool
    let move: (PlanTask.State) -> Void
    let open: () -> Void

    var body: some View {
        HStack(spacing: SjelSpacing.s) {
            Button { move(task.state == .idea ? .open : task.state.isClosed ? .open : .done) } label: {
                Image(systemName: symbol).font(.title3).foregroundStyle(task.state == .doing || task.state == .done ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(SjelText.secondary))
                    .contentTransition(.symbolEffect(.replace)).frame(width: 36, height: 44).contentShape(.rect)
            }
            .buttonStyle(SjelPress())
            .disabled(!canEdit || isSaving)
            .accessibilityLabel(task.state == .idea ? "Make \(task.title) a task" : task.state.isClosed ? "Open \(task.title) again" : "Finish \(task.title)")
            .accessibilityIdentifier("sjel.tasks.tick.\(task.title)")
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title).font(.body.weight(.medium)).strikethrough(task.state.isClosed).foregroundStyle(task.state.isClosed ? AnyShapeStyle(SjelText.secondary) : AnyShapeStyle(.primary))
                    if !details.isEmpty || task.isOverdue(now) {
                        HStack(spacing: SjelSpacing.xs) {
                            if task.isOverdue(now) { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).accessibilityHidden(true) }
                            Text(details)
                            if task.remindAt.map({ $0 > now }) ?? false { Image(systemName: "bell.fill").imageScale(.small).accessibilityLabel("Alert") }
                        }
                        .font(.subheadline).foregroundStyle(SjelText.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens it")
            .accessibilityIdentifier("sjel.tasks.open.\(task.title)")
        }
        .opacity(isSaving ? 0.5 : 1)
    }

    private var symbol: String {
        switch task.state {
        case .idea: "lightbulb"
        case .open: "circle"
        case .doing: "circle.lefthalf.filled"
        case .done: "checkmark.circle.fill"
        case .cancelled: "xmark.circle"
        }
    }

    private var details: String {
        if task.state.isClosed { return [task.closedOn.map { PlanDate.label($0, now: now) }, task.project].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ") }
        return [task.dueText(now), task.minutes.map(sjelDuration), task.project].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
