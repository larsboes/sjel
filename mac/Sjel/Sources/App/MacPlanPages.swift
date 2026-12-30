import SjelKit
import SwiftUI

/// Tasks, events, goals and outfits for all windows of the Mac app.
@MainActor
enum MacPlan {
    static let books = PlanBooks(SjelPaths.records)
    static var hour: Int { Calendar.current.component(.hour, from: .now) }

    static func note(_ text: String) throws { try VaultCapture.captureToInbox(text, vaultRoot: SjelPaths.vault) }

    /// Saves from ⌘K, which is already closed. A problem or the undo shows on the task page.
    static func capture(_ text: String, as kind: PlanCapture.Kind) {
        Task {
            if kind == .note {
                do { try note(text) } catch { books.tasks.fail(error.localizedDescription) }
            } else {
                if !books.tasks.isLoaded { await books.tasks.open() }
                _ = await books.tasks.capture(PlanCapture(text), as: kind)
            }
        }
    }
}

struct MacTasksPage: View {
    private let books = MacPlan.books

    var body: some View {
        @Bindable var books = books
        TasksPage(books.tasks, goals: books.goals.records, hour: MacPlan.hour, chosen: $books.chosenTask, note: MacPlan.note,
                  slots: { AnyView(SlotSheet($0, book: books.tasks, hour: MacPlan.hour).frame(minWidth: 460, minHeight: 520)) })
            .toolbar {
                Button("Copy Reminders…", systemImage: "square.and.arrow.down") { books.copiesReminders = true }
                    .help("Copy lists of Apple Reminders into the tasks, once")
                    .accessibilityIdentifier("sjel.tasks.reminders")
            }
            .sheet(isPresented: $books.copiesReminders) { ReminderImportSheet(book: books.tasks) }
            .task { await books.goals.open() }
    }
}

struct MacEventsPage: View {
    @Environment(\.openURL) private var openURL
    @State private var calendarEvents: [TodayFeed.Event]?
    private let books = MacPlan.books
    private let trips = TripModel.shared
    var body: some View {
        @Bindable var books = books
        EventsPage(books.events, hour: MacPlan.hour, chosen: $books.chosenEvent, facts: EventFacts(calendar: calendarEvents, trip: trips.trip?.plan, places: books.places.records)) {
            openURL(SjelRoute.map(record: "event:\($0.id)").url)
        }
        .onReceive(NotificationCenter.default.publisher(for: DeviceCalendar.changed)) { _ in readCalendar() }
        .task { readCalendar() }
        .task { await books.places.open() }
        .task { if !trips.isLoaded { await trips.load() } }
    }

    private func readCalendar() { calendarEvents = DeviceCalendar.shared.events(days: EventFacts.days) }
}

struct MacGoalsPage: View {
    @State private var planned: [String: Date] = [:]
    private let books = MacPlan.books
    var body: some View {
        @Bindable var books = books
        GoalsPage(books, hour: MacPlan.hour, chosen: $books.chosenGoal, planned: planned,
                  slots: { AnyView(SlotSheet($0, book: books.tasks, hour: MacPlan.hour).frame(minWidth: 460, minHeight: 520)) })
            .onReceive(NotificationCenter.default.publisher(for: DeviceCalendar.changed)) { _ in readCalendar() }
            .task { readCalendar() }
    }

    private func readCalendar() { planned = DeviceCalendar.shared.plannedTasks() }
}

struct MacWeekPage: View {
    let openSweep: () -> Void
    @State private var calendarEvents: [TodayFeed.Event]?
    private let books = MacPlan.books

    var body: some View {
        WeekReviewPage(tasks: books.tasks, events: books.events, goals: books.goals.records, calendarEvents: calendarEvents, hour: MacPlan.hour,
                       extra: AnyView(Section("This Mac") { Button("Open Weekly Sweep", systemImage: "sparkles.rectangle.stack", action: openSweep) }))
            .task { await books.goals.open() }
            .task { calendarEvents = DeviceCalendar.shared.events(days: 7) }
    }
}

/// One glass field over the app in use (⌃⌥N).
struct MacCapturePanel: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var text = ""
    @State private var kind = PlanCapture.Kind.task
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            CaptureBar(text: $text, kind: $kind, startsFocused: true) { capture, kind in
                do {
                    if kind == .note { try MacPlan.note(text) } else {
                        let book = MacPlan.books.tasks
                        if !book.isLoaded { await book.open() }
                        guard await book.capture(capture, as: kind) else {
                            problem = book.problem
                            return false
                        }
                    }
                } catch {
                    problem = error.localizedDescription
                    return false
                }
                close()
                return true
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).padding(.horizontal, SjelSpacing.m) }
        }
        .padding(SjelSpacing.m)
        .frame(width: 560)
        .glassEffect(.regular, in: .rect(cornerRadius: SjelRadius.card))
        .onExitCommand(perform: close)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in close() }
    }

    /// The words stay for the next time when the panel closes without saving.
    private func close() {
        problem = nil
        dismissWindow(id: "capture")
    }
}

/// Copies the chosen lists of Apple Reminders into the tasks. It writes the export first, changes nothing in Reminders and has one undo.
struct ReminderImportSheet: View {
    let book: RecordBook
    @Environment(\.dismiss) private var dismiss
    @State private var reminders: [ReminderItem]?
    @State private var lists: Set<String> = []
    @State private var denied = false
    @State private var working = false
    @State private var problem: String?

    init(book: RecordBook, reminders: [ReminderItem]? = nil) {
        self.book = book
        _reminders = State(initialValue: reminders)
        _lists = State(initialValue: Set((reminders ?? []).filter { !$0.isShared }.map(\.list)))
    }

    var body: some View {
        let plan = ReminderImport(reminders ?? [], lists: lists, known: book.records)
        VStack(alignment: .leading, spacing: SjelSpacing.l) {
            VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                Text("Copy Reminders").font(.title2.bold())
                Text("The tasks of the chosen lists come into Sjel. Reminders stays as it is.").font(.callout).foregroundStyle(SjelText.secondary)
            }
            if denied {
                ContentUnavailableView("No Access to Reminders", systemImage: "lock", description: Text("Allow Sjel in System Settings → Privacy & Security → Reminders."))
            } else if let reminders {
                ScrollView(.horizontal) {
                    HStack(spacing: SjelSpacing.s) {
                        ForEach(names(reminders), id: \.self) { list in
                            SjelChip("\(list) · \(reminders.count { $0.list == list })", isSelected: lists.contains(list)) { lists.formSymmetricDifference([list]) }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                List(plan.rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: SjelSpacing.m) {
                        Image(systemName: row.isKnown ? "checkmark.circle.fill" : "circle").foregroundStyle(row.isKnown ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name).lineLimit(2)
                            Text(detail(row)).font(.caption).foregroundStyle(SjelText.secondary)
                        }
                        Spacer(minLength: SjelSpacing.s)
                        ForEach(row.losses, id: \.self) { SjelStatusPill(text: $0, tint: .orange).help("A task cannot keep this") }
                    }
                    .opacity(row.isKnown ? 0.55 : 1)
                }
                .scrollContentBackground(.hidden)
                .overlay { if plan.rows.isEmpty { ContentUnavailableView("Choose a List", systemImage: "list.bullet") } }
            } else {
                ProgressView("Reading Reminders…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout) }
            HStack {
                Text(summary(plan)).font(.callout).foregroundStyle(SjelText.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.glass)
                Button(plan.new.isEmpty ? "Copy" : "Copy \(plan.new.count)") { copy(plan) }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent)
                    .disabled(plan.new.isEmpty || working || !book.isEditable)
            }
        }
        .padding(SjelSpacing.xl)
        .frame(width: 600, height: 560)
        .task { if reminders == nil { await read() } }
    }

    private func names(_ reminders: [ReminderItem]) -> [String] { Set(reminders.map(\.list)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    private func detail(_ row: ReminderImport.Row) -> String {
        [row.isKnown ? "Already in Sjel" : nil, row.reminder.list, row.reminder.due?.formatted(date: .abbreviated, time: row.reminder.hasTime ? .shortened : .omitted)].compactMap(\.self).joined(separator: " · ")
    }
    private func summary(_ plan: ReminderImport) -> String {
        let losses = plan.new.count { !$0.losses.isEmpty }
        return book.isEditable ? (losses > 0 ? "\(losses) lose a detail that a task cannot keep" : "") : "Connect to the homelab first."
    }

    private func read() async {
        if TodayReminders.access == .notAsked { _ = await TodayReminders.requestAccess() }
        if !book.isLoaded { await book.open() }
        reminders = await TodayReminders.all()
        denied = reminders == nil
    }

    private func copy(_ plan: ReminderImport) {
        guard let store = MacPlan.books.store else { return }
        working = true
        Task {
            defer { working = false }
            do {
                try export(plan.rows.map(\.reminder))
                let undo = try await store.add(plan)
                await book.refresh()
                book.report("\(plan.new.count) tasks copied", undo: undo)
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }

    /// The file keeps what a task cannot hold.
    private func export(_ reminders: [ReminderItem]) throws {
        let folder = URL.applicationSupportDirectory.appending(path: "Sjel/Backups")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        (encoder.dateEncodingStrategy, encoder.outputFormatting) = (.iso8601, [.prettyPrinted, .sortedKeys])
        let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .current, calendar: .current))
        try encoder.encode(reminders).write(to: folder.appending(path: "reminders-\(stamp).json"), options: .atomic)
    }
}
