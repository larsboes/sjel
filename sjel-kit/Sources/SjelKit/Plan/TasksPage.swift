import SwiftUI

/// Tasks and ideas on one page, for the iPhone and the Mac: what counts now first, the rest folded.
public struct TasksPage: View {
    @State private var search = ""
    @State private var project: String?
    @State private var text = ""
    @State private var kind = PlanCapture.Kind.task
    @State private var opened: Set<Folded> = []
    /// The open project of **Later**. Only one is open at a time.
    @State private var openProject: String?
    /// The IDs that the owner chose, while several change together.
    @State private var selection: Set<String>?
    @State private var sorting: Sorting?
    @State private var editing: SharedRecord?
    @State private var details: PlanTask?
    @State private var planning: PlanTask?
    let server: URL?
    let book: RecordBook
    let goals: [SharedRecord]
    /// The places that a task can alert at. Each one has a position.
    let places: [SharedRecord]
    /// The projects with their next steps. Without them the page knows only the names in the tasks.
    let projectBook: RecordBook?
    let hour: Int
    /// The task that a link names. It opens once.
    @Binding var chosen: String?
    let note: (String) throws -> Void
    /// Shows the free time for a task. Nil hides the command.
    let slots: ((PlanTask) -> AnyView)?
    /// Tasks that another place owns, such as the notes of a project.
    let extra: AnyView?

    private enum Folded: Hashable { case ideas, closed }
    private struct Sorting: Identifiable { let id = UUID(), tasks: [PlanTask] }

    /// - Parameter note: writes a line that is no task into the vault.
    public init(_ book: RecordBook, goals: [SharedRecord] = [], places: [SharedRecord] = [], projects: RecordBook? = nil, server: URL? = nil, hour: Int, chosen: Binding<String?> = .constant(nil), note: @escaping (String) throws -> Void, slots: ((PlanTask) -> AnyView)? = nil, extra: AnyView? = nil) {
        self.server = server
        self.places = places.filter { $0.point != nil }
        (self.book, self.goals, projectBook, self.hour, _chosen, self.note, self.slots, self.extra) = (book, goals, projects, hour, chosen, note, slots, extra)
    }

    /// The page in the middle of its work, for the pictures of the tests.
    init(_ book: RecordBook, projects: RecordBook? = nil, project: String?, openProject: String? = nil, selection: Set<String>? = nil, hour: Int, note: @escaping (String) throws -> Void) {
        self.init(book, goals: [], projects: projects, hour: hour, note: note)
        (_project, _openProject, _selection) = (State(initialValue: project), State(initialValue: openProject), State(initialValue: selection))
    }

    public var body: some View {
        let now = Date.now
        let lists = TaskLists(book.records, now: now, search: search, project: project)
        let projects = TaskLists.projects(book.records)
        SjelForm(hour: hour) {
            if let projectBook, let project, let record = named(project, in: projectBook) {
                Section("Next Step") { ProjectStep(project: record, projects: projectBook, tasks: book, open: lists.now + lists.next + lists.later) }
            }
            if !lists.now.isEmpty { Section("Now") { rows(lists.now, now) } }
            if !lists.next.isEmpty { Section("Next") { rows(lists.next, now) } }
            if lists.now.isEmpty, lists.next.isEmpty { Section { quiet(lists) } }
            if search.isEmpty, project == nil, let extra { extra }
            later(lists, now)
            folded("Ideas", .ideas, lists.ideas, now)
            folded("Finished", .closed, Array(lists.closed.prefix(50)), now, count: lists.closed.count)
            if let state { Section {} footer: { Text(state).font(.footnote).foregroundStyle(SjelText.secondary) } }
        }
        .animation(.smooth, value: lists)
        .searchable(text: $search, prompt: "Tasks and ideas")
        .refreshable { await book.refresh() }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: SjelSpacing.xs) {
                if let projectBook { RecordBookBar(projectBook) }
                RecordBookBar(book)
                if let selection { selectionBar(selection, lists, projectNames) } else if book.isEditable { CaptureBar(text: $text, kind: $kind, save: save).padding(.horizontal, SjelSpacing.l).padding(.bottom, SjelSpacing.s) }
            }
            .frame(maxWidth: 720)
        }
        .sheet(item: $editing) { record in
            NavigationStack {
                RecordForm(RecordDraft(.tasks, record: record), book: book, first: ["status", "priority", "due", "repeat", "remind_at", "remind_place", "minutes", "project", "goal"],
                           hidden: ["closed_on"], noun: PlanTask(record)?.state == .idea ? "Idea" : "Task", hour: hour, options: [.goals: goals, .places: places])
            }
            #if os(macOS)
            .frame(minWidth: 460, minHeight: 560)
            #endif
        }
        .sheet(item: $planning) { task in slots?(task) }
        .sheet(item: $details, onDismiss: {
            Task {
                await book.refresh()
                await projectBook?.refresh()
            }
        }) { task in
            NavigationStack {
                SjelWebScreen(server: server, record: SjelWebArea.tasks.path + [task.id])
                    .navigationTitle("Steps and Connections")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Close") { details = nil } }
                    }
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 560)
            #endif
        }
        .sheet(item: $sorting) { TaskSortSheet(book, tasks: $0.tasks, goals: goals, hour: hour) }
        .task { await book.open() }
        .task { await projectBook?.open() }
        .onChange(of: chosen, initial: true) { openChosen() }
        .onChange(of: book.records) { openChosen() }
        .toolbar {
            let canSelect = book.isEditable && !lists.isEmpty
            if selection != nil {
                ToolbarItem(placement: .primaryAction) { Button("Cancel") { selection = nil }.accessibilityIdentifier("sjel.tasks.select.cancel") }
            } else if canSelect || projects.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    // One button for both, because the bar of the iPhone is full.
                    Menu {
                        if canSelect { Button("Select Tasks", systemImage: "checkmark.circle") { selection = [] }.accessibilityIdentifier("sjel.tasks.select") }
                        if projects.count > 1 {
                            Picker("Project", selection: $project) {
                                Text("All Projects").tag(String?.none)
                                ForEach(projects, id: \.self) { Text($0).tag(Optional($0)) }
                            }
                            .pickerStyle(.inline)
                        }
                    } label: {
                        Label(project ?? "Select or Filter", systemImage: project == nil ? "ellipsis" : "line.3.horizontal.decrease.circle.fill")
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
        return await book.capture(capture, as: kind, in: project)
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

    /// A project hides its tasks until a tap. A search and a filter show their few tasks at once.
    @ViewBuilder private func later(_ lists: TaskLists, _ now: Date) -> some View {
        let groups = lists.laterByProject
        if !lists.later.isEmpty {
            Section {
                if groups.count < 2 || !search.isEmpty || project != nil { rows(lists.later, now) } else {
                    ForEach(groups, id: \.project) { group in
                        DisclosureGroup(isExpanded: Binding(get: { openProject == group.project }, set: { openProject = $0 ? group.project : nil })) {
                            if selection != nil { chooseAll(group.tasks) }
                            rows(group.tasks, now, names: false)
                        } label: {
                            LabeledContent(group.project.isEmpty ? "No Project" : group.project, value: "\(group.tasks.count)").font(.body.weight(.medium))
                        }
                        .accessibilityIdentifier("sjel.tasks.later.\(group.project)")
                    }
                }
            } header: {
                HStack {
                    Text("Later \(Text("\(lists.later.count)").foregroundStyle(SjelText.secondary))")
                    Spacer()
                    if lists.unsorted.count > 1, book.isEditable, selection == nil {
                        Button("Sort") { sorting = Sorting(tasks: lists.unsorted) }.buttonStyle(.borderless).foregroundStyle(Color.accentColor).accessibilityHint("Asks about one task after the other").accessibilityIdentifier("sjel.tasks.sort")
                    }
                }
            }
        }
    }

    private func chooseAll(_ tasks: [PlanTask]) -> some View {
        let ids = Set(tasks.map(\.id)), all = ids.isSubset(of: selection ?? [])
        return Button(all ? "None of Them" : "All of Them") { selection = all ? selection?.subtracting(ids) : selection?.union(ids) }
            .buttonStyle(.borderless).foregroundStyle(Color.accentColor).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func selectionBar(_ selection: Set<String>, _ lists: TaskLists, _ projects: [String]) -> some View {
        // Only what the owner still sees, also after a search.
        let chosen = (lists.now + lists.next + lists.later + lists.ideas).filter { selection.contains($0.id) }
        return HStack(spacing: SjelSpacing.l) {
            Text("\(chosen.count) selected").monospacedDigit()
            Spacer(minLength: 0)
            Menu("Change") { changes(chosen, projects) { self.selection = nil } }
                // The menu opens upwards, and would turn the order around.
                .menuOrder(.fixed)
                .fontWeight(.semibold).disabled(chosen.isEmpty).accessibilityIdentifier("sjel.tasks.change")
        }
        .padding(.horizontal, SjelSpacing.l).padding(.vertical, SjelSpacing.m)
        .sjelBarGlass()
        .padding(.horizontal, SjelSpacing.l).padding(.bottom, SjelSpacing.s)
    }

    /// The quick changes for one task or for several. The menu of a row and the one of the selection are the same.
    @ViewBuilder private func changes(_ tasks: [PlanTask], _ projects: [String], then: @escaping () -> Void = {}) -> some View {
        Section { ForEach(PlanMove.lists) { button($0, tasks, then) } }
        Section { ForEach(PlanMove.days) { button($0, tasks, then) } }
        Menu("Project", systemImage: "folder") {
            ForEach([""] + projects, id: \.self) { name in
                Button(name.isEmpty ? "No Project" : name) { Task { if await book.assign(tasks, to: name) != nil { then() } } }
            }
        }
        Section {
            button(.done, tasks, then)
            if tasks.contains(where: { $0.state != .idea }) { button(.idea, tasks, then) }
            button(.cancel, tasks, then)
        }
    }

    private func button(_ move: PlanMove, _ tasks: [PlanTask], _ then: @escaping () -> Void) -> some View {
        Button(move.title, systemImage: move.symbol) { Task { if await book.move(tasks, move) != nil { then() } } }
    }

    /// Two projects with one name stay out, because a task names its project only in words.
    private func named(_ name: String, in book: RecordBook) -> SharedRecord? {
        let found = book.records.filter { $0.name == name }
        return found.count == 1 ? found[0] : nil
    }
    /// The projects that a task can go to: the open ones and the ones that tasks name already.
    private var projectNames: [String] {
        let open = projectBook?.records.filter { !["done", "dropped"].contains($0.fields["status"]?.text) }.map(\.name) ?? []
        return Set(open + TaskLists.projects(book.records)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func canShowDetails(_ task: PlanTask) -> Bool {
        server != nil && !book.isOffline && book.waiting == 0 && !book.saving.contains(task.id)
    }

    private func rows(_ tasks: [PlanTask], _ now: Date, names: Bool = true) -> some View {
        ForEach(tasks) { task in
            TaskRow(task: task, now: now, isSaving: book.saving.contains(task.id), canEdit: book.isEditable, namesProject: names && project == nil,
                    isChosen: task.state.isClosed ? nil : selection.map { $0.contains(task.id) }, move: { move(task, $0) }, open: { open(task) },
                    detailsAction: selection == nil && !task.record.text.isEmpty && canShowDetails(task) ? { details = task } : nil)
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if task.state.isActive { Button("Tomorrow", systemImage: "sunrise") { postpone(task, 1) }.tint(.accentColor) }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if slots != nil, task.state.isActive { Button("Plan", systemImage: "calendar.badge.plus") { planning = task }.tint(.accentColor) }
                    if task.state != .idea { Button("Idea", systemImage: "lightbulb") { move(task, .idea) }.tint(.gray) }
                }
                .contextMenu { if selection == nil { commands(task) } }
        }
    }

    @ViewBuilder private func commands(_ task: PlanTask) -> some View {
        if book.isEditable {
            if task.state.isActive {
                if task.state == .open { Button("Start", systemImage: "play") { move(task, .doing) } }
                if slots != nil { Button("Find Free Time…", systemImage: "calendar.badge.plus") { planning = task } }
                changes([task], projectNames)
            } else {
                Button(task.state == .idea ? "Make a Task" : "Open Again", systemImage: task.state == .idea ? "checkmark.circle" : "arrow.uturn.backward") { move(task, .open) }
            }
            Divider()
            Button("Edit…", systemImage: "pencil") { editing = task.record }
        }
        if canShowDetails(task) {
            Button("Steps and Connections", systemImage: "list.bullet.rectangle") { details = task }
        }
        if let link = task.link { Link(destination: link) { Label("Open Link", systemImage: "link") } }
    }

    /// In a selection a tap chooses.
    private func open(_ task: PlanTask) {
        guard var chosen = selection, !task.state.isClosed else { return editing = task.record }
        if chosen.remove(task.id) == nil { chosen.insert(task.id) }
        selection = chosen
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
    /// Off where the list says the project already.
    var namesProject = true
    /// Nil outside of a selection.
    var isChosen: Bool?
    let move: (PlanTask.State) -> Void
    let open: () -> Void
    let detailsAction: (() -> Void)?

    var body: some View {
        HStack(spacing: SjelSpacing.s) {
            if let isChosen {
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle.dashed").font(.title3).foregroundStyle(isChosen ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(SjelText.secondary))
                    .contentTransition(.symbolEffect(.replace)).frame(width: 36, height: 44).accessibilityHidden(true)
            } else {
                Button { move(task.state == .idea ? .open : task.state.isClosed ? .open : .done) } label: {
                    Image(systemName: symbol).font(.title3).foregroundStyle(task.state == .doing || task.state == .done ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(SjelText.secondary))
                        .contentTransition(.symbolEffect(.replace)).frame(width: 36, height: 44).contentShape(.rect)
                }
                .buttonStyle(SjelPress())
                .disabled(!canEdit || isSaving)
                .accessibilityLabel(task.state == .idea ? "Make \(task.title) a task" : task.state.isClosed ? "Open \(task.title) again" : "Finish \(task.title)")
                .accessibilityIdentifier("sjel.tasks.tick.\(task.title)")
            }
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title).font(.body.weight(.medium)).strikethrough(task.state.isClosed).foregroundStyle(task.state.isClosed ? AnyShapeStyle(SjelText.secondary) : AnyShapeStyle(.primary))
                    if !details.isEmpty || task.isOverdue(now) {
                        HStack(spacing: SjelSpacing.xs) {
                            if task.isOverdue(now) { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).accessibilityHidden(true) }
                            Text(details)
                            if task.remindAt.map({ $0 > now }) ?? false { Image(systemName: "bell.fill").imageScale(.small).accessibilityLabel("Alert") }
                            if task.remindPlace != nil, task.state.isActive { Image(systemName: "mappin.circle.fill").imageScale(.small).accessibilityLabel("Alert at a place") }
                        }
                        .font(.subheadline).foregroundStyle(SjelText.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint(isChosen == nil ? "Opens it" : "Selects it")
            .accessibilityAddTraits(isChosen == true ? .isSelected : [])
            .accessibilityIdentifier("sjel.tasks.open.\(task.title)")
            if let detailsAction {
                Button(action: detailsAction) {
                    Image(systemName: "list.bullet.rectangle").frame(width: 44, height: 44).contentShape(.rect)
                }
                .buttonStyle(SjelPress())
                .accessibilityLabel("Steps and connections for \(task.title)")
                .help("Steps and Connections")
            }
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
        return [task.dueText(now), task.repeats, task.minutes.map(sjelDuration), namesProject ? task.project : nil].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
