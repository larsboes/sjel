import Foundation
import Observation
import SjelKit

/// The mails of the review and what the owner decided. The mails stay in memory: nothing of them is written to a file or a log.
@MainActor @Observable
final class MailReview {
    static let shared = MailReview(tool: .live, books: MacPlan.books, desk: SjelPaths.webApp.flatMap { app in SjelPaths.tripEditor.map { BookingDesk(server: app, editor: $0) } }, note: MacPlan.note)
    /// Threads that one click on **Load** reads.
    static let limit = 20

    enum Phase: Equatable { case idle, loading, loaded, failed(MailProblem) }
    enum Group: String, CaseIterable, Identifiable {
        case save = "Save Something", look = "Look At", archive = "Can Go"
        var id: Self { self }
    }
    enum Decision: Equatable { case kept, archived, trashed }
    /// Something to take back.
    struct Step: Identifiable {
        let id = UUID()
        /// For the menu: `Undo Archive`.
        let name: String
        /// Nil for a note, which Sjel cannot take out of the vault again.
        let undo: (@MainActor () async throws -> Void)?
    }

    private(set) var phase = Phase.idle
    private(set) var mails: [ReviewMail] = []
    private(set) var decisions: [ReviewMail.ID: Decision] = [:]
    /// What a mail became, for example `Task`.
    private(set) var saved: [ReviewMail.ID: String] = [:]
    /// The bookings that are in a trip.
    private(set) var booked: [ReviewMail.ID: AddedBooking] = [:]
    /// The trips that can take a booking.
    private(set) var trips: [BookingTrip] = []
    /// Why there are none. Nil when the homelab answered.
    private(set) var tripsProblem: String?
    /// The mails with an action on its way.
    private(set) var working: Set<ReviewMail.ID> = []
    private(set) var steps: [Step] = []
    private(set) var isUndoing = false
    /// What the bar at the bottom says.
    private(set) var message: String?
    private(set) var problem: String?
    var forms: [ReviewMail.ID: MailForm] = [:]
    var selection: ReviewMail.ID?

    @ObservationIgnored private let tool: MailTool
    @ObservationIgnored private let books: PlanBooks
    /// Nil without the address of the homelab. Then a booking waits as a task.
    @ObservationIgnored private let desk: BookingDesk?
    @ObservationIgnored private let note: @MainActor (String) throws -> Void

    init(tool: MailTool, books: PlanBooks, desk: BookingDesk? = nil, note: @escaping @MainActor (String) throws -> Void) {
        (self.tool, self.books, self.desk, self.note) = (tool, books, desk, note)
    }

    // MARK: Lists

    var groups: [(group: Group, mails: [ReviewMail])] {
        let open = mails.filter { decisions[$0.id] == nil }
        return Group.allCases.compactMap { group in
            let found = open.filter { Self.group($0) == group }
            return found.isEmpty ? nil : (group, found)
        }
    }
    /// The order on screen, for the keyboard.
    var order: [ReviewMail] { groups.flatMap(\.mails) }
    var selected: ReviewMail? { order.first { $0.id == selection } }

    /// By the proposal and not by the form, so a mail does not jump while the owner edits it.
    static func group(_ mail: ReviewMail) -> Group {
        if let kind = mail.suggestion?.kind, kind != .none { return .save }
        return mail.proposal == .archive ? .archive : .look
    }

    func step(by offset: Int) {
        let order = order
        guard !order.isEmpty else { return }
        let index = order.firstIndex { $0.id == selection }
        selection = order[index.map { min(max($0 + offset, 0), order.count - 1) } ?? 0].id
    }

    // MARK: Load

    var canSignOut: Bool { phase != .loading && working.isEmpty && !isUndoing }

    func clearAccount() {
        phase = .idle
        mails = []
        selection = nil
        forms = [:]
        decisions = [:]
        saved = [:]
        booked = [:]
        steps = []
        dismiss()
    }

    /// Reads Gmail. It runs only after a click.
    func load() async {
        guard phase != .loading, working.isEmpty, !isUndoing else { return }
        phase = .loading
        // Both at once, so the form of a booking opens with its trip.
        async let trips: Void = loadTrips()
        let queue = await tool.queue(Self.limit)
        await trips
        switch queue {
        case .failure(let problem): phase = .failed(problem)
        case .success(let found):
            mails = found
            (decisions, saved, booked) = ([:], [:], [:])
            forms = Dictionary(uniqueKeysWithValues: found.map { ($0.id, MailForm($0)) })
            for book in [books.tasks, books.events, books.items] { await book.open() }
            findSaved(in: found)
            selection = order.first?.id
            phase = .loaded
        }
    }

    /// A mail that already has a record says so, so that a second look adds nothing twice.
    private func findSaved(in mails: [ReviewMail]) {
        for mail in mails { if let added = BookingDesk.added(mail.link, in: trips) { note(added, for: mail.id) } }
        for (book, title) in [(books.tasks, "Task"), (books.events, "Event"), (books.items, "Gear")] {
            for mail in mails where saved[mail.id] == nil {
                let link = mail.link.absoluteString
                if book.records.contains(where: { $0.fields["url"]?.text == link || $0.text.contains("(\(link))") }) { saved[mail.id] = title }
            }
        }
    }

    // MARK: Trips

    private func loadTrips() async {
        guard let desk else { return }
        do throws(BookingFailure) { (trips, tripsProblem) = (try await desk.trips(), nil) } catch { (trips, tripsProblem) = ([], error.localizedDescription) }
    }

    private func note(_ added: AddedBooking, for id: ReviewMail.ID) { (booked[id], saved[id]) = (added, MailResult.booking.title) }

    /// Where the booking of this mail goes: the choice of the owner, else the trip with its day, else a task.
    /// Nil while the day is unknown, or when the owner changed it to one without a trip. So the form stays open while they correct it.
    func home(_ mail: ReviewMail) -> MailForm.Home? {
        guard let form = forms[mail.id], !trips.isEmpty else { return .task }
        if let home = form.home, home == .task || trips.contains(where: { home == .trip($0.id) }) { return home }
        if let trip = BookingTrip.proposed(for: form.booking, in: trips) { return .trip(trip.id) }
        return form.booking.day.isEmpty || form.booking.day != form.readDay ? nil : .task
    }

    func trip(_ mail: ReviewMail) -> BookingTrip? {
        guard case .trip(let id) = home(mail) else { return nil }
        return trips.first { $0.id == id }
    }

    /// The trips to choose from: the ones with the day of the booking, and the others that are not over.
    func choices(_ mail: ReviewMail, now: Date = .now) -> (fitting: [BookingTrip], others: [BookingTrip]) {
        let day = forms[mail.id]?.booking.day ?? "", today = PlanDate.text(day: now)
        return (trips.filter { $0.contains(day) }, trips.filter { !$0.contains(day) && ($0.end >= today || forms[mail.id]?.home == .trip($0.id)) })
    }

    // MARK: Decide

    func canSave(_ mail: ReviewMail) -> Bool {
        guard saved[mail.id] == nil, !working.contains(mail.id), let form = forms[mail.id] else { return false }
        guard form.result == .booking, home(mail) != .task else { return form.canSave }
        return missing(mail) == nil
    }

    /// Why the booking cannot go into a trip yet.
    func missing(_ mail: ReviewMail) -> String? {
        guard let booking = forms[mail.id]?.booking, home(mail) != .task else { return nil }
        if let trip = trip(mail) { return booking.problem(in: trip) }
        return booking.day.isEmpty ? "Add the day to find it, or choose one." : "No trip has this day. Choose one, or keep it as a task."
    }
    /// Only after the result is safe, or when the owner wants none.
    func canArchive(_ mail: ReviewMail) -> Bool { !working.contains(mail.id) && (saved[mail.id] != nil || forms[mail.id]?.result == MailResult.none) }
    /// Nil when the mail can go to the Trash.
    func trashBlock(_ mail: ReviewMail) -> String? {
        if !canArchive(mail) { return "Save the result first, or choose Nothing" }
        return mail.trashAfterSaving && saved[mail.id] != nil ? nil : mail.trashBlocked
    }

    /// T and E: the first press shows the form of the kind, and the second one saves it.
    func choose(_ result: MailResult) async {
        guard let mail = selected, saved[mail.id] == nil else { return }
        if forms[mail.id]?.result == result { await save(mail) } else { forms[mail.id]?.result = result }
    }

    func save(_ mail: ReviewMail) async {
        guard canSave(mail), let form = forms[mail.id] else { return }
        working.insert(mail.id)
        defer { working.remove(mail.id) }
        if form.result == .booking, let desk, let trip = trip(mail) { return await add(form.booking, of: mail, to: trip, at: desk) }
        do {
            var undo: RecordUndo?, isWaiting = false
            if let kind = form.result.kind, let draft = form.draft {
                let book = book(kind)
                (undo, isWaiting) = try await create(kind, draft, in: book, link: mail.link)
            } else {
                try note("\(form.note.trimmingCharacters(in: .whitespacesAndNewlines)) ([Mail](\(mail.link.absoluteString)))")
            }
            saved[mail.id] = form.result.title
            let id = mail.id
            done("Save \(form.result.title)", isWaiting ? "\(form.result.title) saved on this Mac. It goes out with the next connection." : "\(form.result.title) saved") {
                guard let undo else { return nil }
                return { [weak self] in
                    try await undo()
                    self?.saved[id] = nil
                    self?.selection = id
                    if let kind = form.result.kind { await self?.book(kind).refresh() }
                }
            }
        } catch { fail(error.localizedDescription) }
    }

    private func add(_ booking: BookingDraft, of mail: ReviewMail, to trip: BookingTrip, at desk: BookingDesk) async {
        do throws(BookingFailure) {
            let added = try await desk.add(booking, mail: mail.link, from: mail.sender, to: trip.id)
            note(added, for: mail.id)
            done("Add to \(added.tripTitle)", "Added to \(added.tripTitle)") {
                { [weak self] in
                    try await desk.undo(added)
                    self?.saved[mail.id] = nil
                    self?.booked[mail.id] = nil
                    self?.selection = mail.id
                }
            }
        } catch {
            fail(error.localizedDescription)
            // The trip can have other days now.
            await loadTrips()
        }
    }

    private func create(_ kind: RecordKind, _ draft: RecordDraft, in book: RecordBook, link: URL) async throws -> (RecordUndo, Bool) {
        guard let store = books.store else { throw RecordStore.Failure.unreachable }
        if !book.isLoaded { await book.open() }
        if !book.isEditable, book.isOffline { throw RecordStore.Failure.unreachable }
        // The name keeps its words: only signs that a record refuses go.
        let name = PlanCapture(draft.name, ignoring: Set(PlanCapture.Part.allCases)).recordName
        let undo = try await store.create(kind, name: name, values: draft.changes, text: draft.text)
        await book.refresh()
        return (undo, book.isOffline)
    }

    private func book(_ kind: RecordKind) -> RecordBook {
        switch kind {
        case .events: books.events
        case .items: books.items
        default: books.tasks
        }
    }

    /// Leaves the mail in the inbox and out of this list.
    func keep(_ mail: ReviewMail) {
        guard !working.contains(mail.id) else { return }
        decide(mail, .kept)
        done("Keep", "Stays in the inbox") { { [weak self] in self?.reopen(mail) } }
    }

    func archive(_ mail: ReviewMail) async {
        guard canArchive(mail) else { return fail("Save the result first, or choose Nothing.") }
        await move(mail, .archive)
    }

    func trash(_ mail: ReviewMail) async {
        if let reason = trashBlock(mail) { return fail(reason) }
        await move(mail, .trash)
    }

    private func move(_ mail: ReviewMail, _ move: MailTool.Move) async {
        working.insert(mail.id)
        defer { working.remove(mail.id) }
        do {
            let moved = try await tool.move(move, thread: mail.id, messages: mail.messageIds)
            let title = move == .trash ? "Move to Trash" : "Archive"
            if moved.error == nil { decide(mail, move == .trash ? .trashed : .archived) }
            guard !moved.changed.isEmpty else {
                return moved.error.map(fail) ?? say("It was not in the inbox any more")
            }
            var remaining = moved.changed
            done(title, move == .trash ? "In the Trash" : "Archived") { [tool] in
                { [weak self] in
                    let back = try await tool.move(move.back, thread: mail.id, messages: remaining)
                    remaining.removeAll { back.changed.contains($0) }
                    if let error = back.error { throw MailProblem.failed(error) }
                    self?.reopen(mail)
                }
            }
            if let error = moved.error { fail("Only \(moved.changed.count) of \(mail.messageIds.count) messages moved. \(error)") }
        } catch { fail(error.message) }
    }

    /// Takes the mail out of the list and goes on to the next one.
    private func decide(_ mail: ReviewMail, _ decision: Decision) {
        let before = order, index = before.firstIndex { $0.id == mail.id } ?? 0
        decisions[mail.id] = decision
        if selection == mail.id { selection = (before.dropFirst(index + 1).first ?? before.prefix(index).last)?.id }
    }

    private func reopen(_ mail: ReviewMail) {
        // The list can be a newer one.
        if !mails.contains(where: { $0.id == mail.id }) {
            mails.append(mail)
            forms[mail.id] = MailForm(mail)
            findSaved(in: [mail])
        }
        decisions[mail.id] = nil
        selection = mail.id
    }

    // MARK: Undo

    var pendingUndo: String? {
        guard let last = steps.last, last.undo != nil else { return nil }
        return last.name
    }

    private func done(_ name: String, _ text: String, undo: () -> (@MainActor () async throws -> Void)?) {
        steps.append(Step(name: name, undo: undo()))
        say(text)
    }
    private func say(_ text: String) { (message, problem) = (text, nil) }
    private func fail(_ text: String) { (message, problem) = (nil, text) }
    func dismiss() { (message, problem) = (nil, nil) }

    func undo() async {
        guard !isUndoing, working.isEmpty, phase != .loading, let step = steps.last else { return }
        guard let undo = step.undo else {
            // Said once, so that the next undo reaches the step before it.
            steps.removeLast()
            return fail("A note stays in the vault. Delete the line in the Inbox note.")
        }
        isUndoing = true
        defer { isUndoing = false }
        do {
            try await undo()
            steps.removeAll { $0.id == step.id }
            say("Undone: \(step.name)")
        } catch BookingFailure.cannotUndo {
            // Trying again cannot help, so the next undo reaches the step before it.
            steps.removeAll { $0.id == step.id }
            fail(BookingFailure.cannotUndo.localizedDescription)
        } catch { fail((error as? MailProblem)?.message ?? error.localizedDescription) }
    }
}
