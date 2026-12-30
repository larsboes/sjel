import SwiftUI

/// Things to go to: the open questions first, each with Go, Maybe and Not.
public struct EventsPage: View {
    @State private var text = ""
    @State private var isReading = false
    @State private var draft: Draft?
    @State private var adding: PlanEvent?
    @State private var opened: Set<String> = []
    @State private var advice: [String: EventAdvice] = [:]
    /// The event that got a verdict a moment ago. The bar asks for a short reason.
    @State private var judged: String?
    let book: RecordBook
    let hour: Int
    @Binding var chosen: String?
    let reader: EventPageReader
    /// What the device knows for the hints under the events.
    let facts: EventFacts
    /// Shows a place on the map of the app. Nil hides the command.
    let showOnMap: ((PlanEvent) -> Void)?

    private struct Known: Equatable {
        let records: [SharedRecord]
        let facts: EventFacts
    }
    private struct Draft: Identifiable {
        let id = UUID()
        let draft: RecordDraft
    }
    static let first = ["verdict", "reason", "day", "time", "end_time", "venue", "city", "price", "url"]

    public init(_ book: RecordBook, hour: Int, chosen: Binding<String?> = .constant(nil), reader: EventPageReader = EventPageReader(), facts: EventFacts = EventFacts(), showOnMap: ((PlanEvent) -> Void)? = nil) {
        (self.book, self.hour, _chosen, self.reader, self.facts, self.showOnMap) = (book, hour, chosen, reader, facts, showOnMap)
    }

    public var body: some View {
        let now = Date.now
        let all = book.records.map { PlanEvent($0) }.sorted { ($0.start ?? $0.day ?? .distantFuture, $0.title) < ($1.start ?? $1.day ?? .distantFuture, $1.title) }
        let next = all.filter { !$0.isOver(now) }
        SjelForm(hour: hour) {
            section("Go or not?", next.filter { $0.verdict == nil }, now)
            section("Going", next.filter { $0.verdict == .go }, now)
            section("Maybe", next.filter { $0.verdict == .maybe }, now)
            if next.allSatisfy({ $0.verdict == .not }) {
                Section { Text(book.isLoaded ? "No events. Paste a link to add one." : "Loading").foregroundStyle(SjelText.secondary) }
            }
            folded("Not going", next.filter { $0.verdict == .not }, now)
            folded("Past", all.filter { $0.isOver(now) }.reversed(), now)
        }
        .animation(.smooth, value: book.records)
        .refreshable { await book.refresh() }
        .safeAreaBar(edge: .bottom) {
            VStack(spacing: SjelSpacing.xs) {
                RecordBookBar(book)
                if let judged = judged.flatMap(book.record).map({ PlanEvent($0) }), let verdict = judged.verdict, book.isEditable {
                    EventReasonBar(verdict: verdict, reason: judged.reason) { keep($0, for: judged) } close: { self.judged = nil }.id(judged.id + verdict.rawValue)
                } else if book.isEditable { linkBar }
            }
            .frame(maxWidth: 720)
        }
        .sheet(item: $draft) { item in
            NavigationStack { RecordForm(item.draft, book: book, first: Self.first, noun: "Event", hour: hour) }
            #if os(macOS)
                .frame(minWidth: 460, minHeight: 600)
            #endif
        }
        #if canImport(EventKit)
        .sheet(item: $adding) { EventCalendarSheet(event: $0, book: book, hour: hour) }
        #endif
        .task { await book.open() }
        .task(id: Known(records: book.records, facts: facts)) { advice = EventAdvice.open(book.records.map { PlanEvent($0) }, facts: facts, now: .now) }
        .onChange(of: chosen, initial: true) { openChosen() }
        .onChange(of: book.records) { openChosen() }
        .navigationTitle("Events")
    }

    private var linkBar: some View {
        HStack(spacing: SjelSpacing.m) {
            Image(systemName: "link").foregroundStyle(Color.accentColor).accessibilityHidden(true)
            TextField("Paste an event link", text: $text).textFieldStyle(.plain).onSubmit(read).submitLabel(.go).accessibilityIdentifier("sjel.events.link")
            if isReading { ProgressView().controlSize(.small) } else if text.isEmpty {
                PasteButton(payloadType: String.self) { found in
                    guard let first = found.first else { return }
                    Task { @MainActor in text = first; read() }
                }
                .labelStyle(.iconOnly).buttonBorderShape(.circle).controlSize(.small)
            } else {
                Button("Read Event", systemImage: "arrow.up.circle.fill", action: read).labelStyle(.iconOnly).font(.title2).buttonStyle(SjelPress()).foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.m)
        .sjelBarGlass()
        .padding(.horizontal, SjelSpacing.l)
        .padding(.bottom, SjelSpacing.s)
    }

    /// A link is read on this device. Other words become an event with the day and the time in them.
    private func read() {
        let capture = PlanCapture(text)
        guard !isReading, !capture.title.isEmpty else { return }
        isReading = true
        Task {
            defer { isReading = false }
            if let link = capture.link {
                do {
                    let found = try await reader.read(link)
                    draft = Draft(draft: RecordDraft(.events, name: found.name, values: found.values))
                } catch {
                    book.fail(error.localizedDescription)
                    draft = Draft(draft: RecordDraft(.events, name: "", values: ["url": .text(link.absoluteString)]))
                }
            } else {
                var values: [String: RecordValue] = [:]
                if let day = capture.day { values["day"] = .text(PlanDate.text(day: day)) }
                if let time = capture.time { values["time"] = .text(String(format: "%02d:%02d", time / 60, time % 60)) }
                draft = Draft(draft: RecordDraft(.events, name: capture.recordName, values: values))
            }
            text = ""
        }
    }

    private func openChosen() {
        guard let id = chosen, let record = book.record(id) else { return }
        (draft, chosen) = (Draft(draft: RecordDraft(.events, record: record)), nil)
    }

    @ViewBuilder private func section(_ title: String, _ events: [PlanEvent], _ now: Date) -> some View {
        if !events.isEmpty { Section(title) { rows(events, now) } }
    }
    @ViewBuilder private func folded(_ title: String, _ events: [PlanEvent], _ now: Date) -> some View {
        if !events.isEmpty {
            Section {
                DisclosureGroup(isExpanded: Binding(get: { opened.contains(title) }, set: { if $0 { opened.insert(title) } else { opened.remove(title) } })) { rows(events, now) } label: {
                    LabeledContent(title, value: "\(events.count)").font(.body.weight(.medium))
                }
            }
        }
    }

    private func rows(_ events: [PlanEvent], _ now: Date) -> some View {
        ForEach(events) { event in
            EventRow(event: event, advice: advice[event.id], now: now, canEdit: book.isEditable && !book.saving.contains(event.id), judge: { judge(event, $0) }, open: { draft = Draft(draft: RecordDraft(.events, record: event.record)) })
                .contextMenu {
                    if event.verdict != .not, event.day != nil, !event.isOver(now) { Button("Add to Calendar…", systemImage: "calendar.badge.plus") { adding = event } }
                    if event.position != nil, let showOnMap { Button("Show on Map", systemImage: "map") { showOnMap(event) } }
                    if let link = event.link { Link(destination: link) { Label("Open Page", systemImage: "safari") } }
                    Button("Edit…", systemImage: "pencil") { draft = Draft(draft: RecordDraft(.events, record: event.record)) }
                }
        }
    }

    private func judge(_ event: PlanEvent, _ verdict: PlanEvent.Verdict) {
        // A second tap takes the answer back.
        let new = event.verdict == verdict ? "" : verdict.rawValue
        Task {
            let isSaved = await book.save(event.record, values: ["verdict": .text(new)], done: "\(new.isEmpty ? "Open again" : verdict.title): \(event.title)")
            judged = isSaved && !new.isEmpty ? event.id : nil
        }
    }

    /// The verdict is saved already, so a reason is one more change with its own way back.
    private func keep(_ reason: String, for event: PlanEvent) {
        judged = nil
        Task { await book.save(event.record, values: ["reason": .text(reason)], done: reason.isEmpty ? "Reason removed: \(event.title)" : "Reason saved: \(event.title)") }
    }
}

struct EventRow: View {
    let event: PlanEvent
    let advice: EventAdvice?
    let now: Date
    let canEdit: Bool
    let judge: (PlanEvent.Verdict) -> Void
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: SjelSpacing.m) {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                        if !event.detail(now).isEmpty { Text(event.detail(now)).font(.subheadline).foregroundStyle(SjelText.secondary) }
                        if !event.reason.isEmpty { Text(event.reason).font(.footnote).foregroundStyle(SjelText.secondary).lineLimit(2) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                VerdictButtons(event: event, judge: judge).disabled(!canEdit)
            }
            if let advice { EventAdviceLine(advice: advice) }
        }
    }
}

/// `Go? Free that evening · About 12 km from home`. A hint, so it has no button and no colour of its own.
struct EventAdviceLine: View {
    let advice: EventAdvice

    var body: some View {
        Group {
            if let verdict = advice.verdict { Text("\(Text("\(verdict.title)?").fontWeight(.semibold).foregroundStyle(.primary)) \(advice.text)") } else { Text(advice.text) }
        }
        .font(.footnote).foregroundStyle(SjelText.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(advice.verdict.map { "Suggestion: \($0.title). \(advice.text)" } ?? advice.text)
        .accessibilityIdentifier("sjel.events.advice")
    }
}

/// Takes the place of the link field for a moment after a verdict. The reason is optional, so the bar goes by itself.
struct EventReasonBar: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var text: String
    @FocusState private var isTyping: Bool
    let verdict: PlanEvent.Verdict
    let reason: String
    let save: (String) -> Void
    let close: () -> Void

    init(verdict: PlanEvent.Verdict, reason: String, save: @escaping (String) -> Void, close: @escaping () -> Void) {
        _text = State(initialValue: reason)
        (self.verdict, self.reason, self.save, self.close) = (verdict, reason, save, close)
    }

    private var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        HStack(spacing: SjelSpacing.m) {
            Image(systemName: "text.bubble").foregroundStyle(Color.accentColor).accessibilityHidden(true)
            TextField("Why \(verdict.title)? Optional", text: $text).textFieldStyle(.plain).focused($isTyping).onSubmit(finish).submitLabel(.done).accessibilityIdentifier("sjel.events.why")
            if words != reason {
                Button("Save Reason", systemImage: "arrow.up.circle.fill", action: finish).labelStyle(.iconOnly).font(.title2).buttonStyle(SjelPress()).foregroundStyle(Color.accentColor)
                    .accessibilityIdentifier("sjel.events.why.save")
            } else {
                Button("No Reason", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(SjelPress()).foregroundStyle(SjelText.secondary)
                    .accessibilityIdentifier("sjel.events.why.close")
            }
        }
        .padding(.horizontal, SjelSpacing.l)
        .padding(.vertical, SjelSpacing.m)
        .sjelBarGlass()
        .padding(.horizontal, SjelSpacing.l)
        .padding(.bottom, SjelSpacing.s)
        .task(id: isTyping) {
            guard !isTyping, !voiceOver else { return }
            try? await Task.sleep(for: SjelUndoBar.duration)
            if !Task.isCancelled, words == reason { close() }
        }
    }

    private func finish() { if words == reason { close() } else { save(words) } }
}

/// Three small circles. The chosen one is filled.
struct VerdictButtons: View {
    let event: PlanEvent
    let judge: (PlanEvent.Verdict) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PlanEvent.Verdict.allCases) { verdict in
                let isOn = event.verdict == verdict
                Button { judge(verdict) } label: {
                    Image(systemName: verdict.symbol).font(.footnote.weight(.bold))
                        .foregroundStyle(isOn ? AnyShapeStyle(SjelText.onAccent) : AnyShapeStyle(SjelText.secondary))
                        .frame(width: 30, height: 30)
                        .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary.opacity(0.6)), in: .circle)
                        .frame(width: 38, height: 44).contentShape(.rect)
                }
                .buttonStyle(SjelPress())
                .accessibilityLabel("\(verdict.title), \(event.title)")
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .accessibilityIdentifier("sjel.events.\(verdict.rawValue).\(event.title)")
            }
        }
        .sensoryFeedback(.selection, trigger: event.verdict)
    }
}

#if canImport(EventKit)
/// Puts an event into a calendar after a look at what lies beside it.
struct EventCalendarSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("sjel.events.calendar") private var calendarID = ""
    @State private var calendars: [CalendarOption] = []
    @State private var beside: [TodayFeed.Event] = []
    @State private var canAsk = false
    let event: PlanEvent
    let book: RecordBook
    let hour: Int

    private var slot: DateInterval? {
        event.slot ?? event.day.map { DateInterval(start: $0, end: max(event.lastDay ?? $0, $0)) }
    }

    var body: some View {
        NavigationStack {
            SjelForm(hour: hour) {
                Section {
                    Text(event.title).font(.title3.weight(.semibold))
                    Text(event.detail(.now)).foregroundStyle(SjelText.secondary)
                    if event.start != nil, event.end == nil { Text("The end is not known, so the event gets 2 hours.").font(.footnote).foregroundStyle(SjelText.secondary) }
                }
                if !beside.isEmpty {
                    Section("At that time") {
                        ForEach(Array(beside.enumerated()), id: \.offset) { Text("\(PlanDate.text(time: $1.start)) – \(PlanDate.text(time: $1.end))  \($1.title)") }
                    }
                }
                Section {
                    if canAsk { Button("Use My Calendars", systemImage: "calendar.badge.checkmark") { Task { await DeviceCalendar.shared.ask(); load() } } }
                    else if calendars.isEmpty { Text("Sjel has no access to your calendars. Allow it in the system settings.").foregroundStyle(SjelText.secondary) }
                    else { Picker("Calendar", selection: $calendarID) { ForEach(calendars) { Text("\($0.name) · \($0.account)").tag($0.id) } } }
                }
            }
            .navigationTitle("Add to Calendar")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Add", action: add).disabled(calendars.isEmpty || slot == nil) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
        .task { load() }
    }

    private func load() {
        canAsk = DeviceCalendar.shared.canAsk
        calendars = DeviceCalendar.shared.writable
        if !calendars.contains(where: { $0.id == calendarID }) { calendarID = (calendars.first(where: \.isOn) ?? calendars.first)?.id ?? "" }
        if let slot, event.start != nil {
            beside = (DeviceCalendar.shared.events(now: slot.start, days: 2) ?? []).filter { !$0.allDay && $0.start < slot.end && $0.end > slot.start }
        }
    }

    private func add() {
        guard let slot else { return }
        do {
            let place = [event.venue, event.city].filter { !$0.isEmpty }.joined(separator: ", ")
            // The owner saw above what lies at that time.
            let undo = try DeviceCalendar.shared.add(event.title, slot, allDay: event.start == nil, place: place.isEmpty ? nil : place, link: event.link ?? SjelRoute.event(event.id).url, to: calendarID, force: true)
            book.report("In your calendar: \(event.title)") { try await undo() }
        } catch { book.fail(error.localizedDescription) }
        dismiss()
    }
}
#endif
