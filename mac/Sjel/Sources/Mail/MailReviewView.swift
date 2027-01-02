import SjelKit
import SwiftUI

struct MacMailPage: View {
    @Environment(SjelNavigator.self) private var navigator: SjelNavigator?

    var body: some View {
        MailReviewView(review: .shared, hour: MacPlan.hour, tripPage: SjelPaths.tripPage) { navigator?.open(.web(.trips), asWebPage: true) }
            .navigationTitle("Mail")
    }
}

/// The mails that `mail-triage` prepared on the left, and one mail with its result on the right. Nothing happens in Gmail without a click.
struct MailReviewView: View {
    @Environment(\.openSettings) private var openSettings
    @Environment(\.undoManager) private var undoManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var listFocused: Bool
    @Bindable var review: MailReview
    let hour: Int
    /// The page of a trip in the web app.
    let tripPage: (BookingTrip.ID) -> URL?
    let openPlanner: () -> Void

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .bottom) { bar }
            .toolbar {
                if review.phase == .loaded {
                    Button("Load Again", systemImage: "arrow.clockwise", action: load)
                        .disabled(!review.working.isEmpty)
                        .help("Read the newest \(MailReview.limit) threads of the inbox again")
                        .accessibilityIdentifier("sjel.mail.reload")
                }
            }
            .onChange(of: review.steps.last?.id, initial: true) { registerUndo() }
            .onDisappear { undoManager?.removeAllActions(withTarget: review) }
    }

    @ViewBuilder private var content: some View {
        switch review.phase {
        case .idle:
            MailStart(symbol: "envelope.open", title: "Review the Inbox",
                      text: "Load reads the newest \(MailReview.limit) threads of your Gmail inbox, with their text. They stay on this Mac, and no model sees them. Gmail changes only when you archive a mail or move it to the Trash.",
                      button: "Load Mail", action: load)
        case .loading:
            VStack(spacing: SjelSpacing.m) {
                ProgressView()
                Text("Reading \(MailReview.limit) threads").foregroundStyle(SjelText.secondary)
            }
            .accessibilityElement(children: .combine)
        case .failed(let problem): failure(problem)
        case .loaded:
            if review.order.isEmpty { empty } else { columns }
        }
    }

    // MARK: Pages without a mail

    @ViewBuilder private func failure(_ problem: MailProblem) -> some View {
        switch problem {
        case .offline: MailStart(symbol: "wifi.slash", title: "Gmail Does Not Answer", text: "Check the connection. Nothing was changed.", button: "Try Again", action: load)
        case .access:
            if ConnectionSettings.shared.gmail == .connected {
                MailStart(symbol: "envelope", title: "Gmail Connected", text: "Load the inbox when you’re ready.", button: "Load Mail", action: load)
            } else {
                MailStart(symbol: "lock", title: "Reconnect Gmail", text: "Check your Google account in Settings → Connections.", button: "Open Connections") {
                    ConnectionSettings.shared.open(.connections, using: openSettings)
                }
            }
        case .missing(let text): MailStart(symbol: "shippingbox", title: "A Tool Is Missing", text: text, button: "Try Again", action: load)
        case .failed(let text): MailStart(symbol: "exclamationmark.triangle", title: "The Inbox Did Not Load", text: "Nothing was changed.", detail: text, button: "Try Again", action: load)
        }
    }

    private var empty: some View {
        let left = review.decisions.values.count { $0 == .kept }
        return MailStart(symbol: "checkmark.circle", title: review.mails.isEmpty ? "The Inbox Is Empty" : "All Decided",
                         text: review.mails.isEmpty ? "There is nothing to review." : left == 0 ? "Load again to see the next mails." : "\(sjelCount(left, "mail")) stay in the inbox.",
                         button: "Load Again", action: load)
    }

    // MARK: List and mail

    private var columns: some View {
        HStack(spacing: 0) {
            list.frame(width: 330)
            if let mail = review.selected {
                MailDetail(review: review, mail: mail, hour: hour, tripPage: tripPage, openPlanner: openPlanner) { listFocused = true }
                    .id(mail.id)
                    .onExitCommand { listFocused = true }
            } else {
                ContentUnavailableView("Choose a Mail", systemImage: "envelope").frame(maxWidth: .infinity)
            }
        }
    }

    private var list: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: SjelSpacing.l) {
                    ForEach(review.groups, id: \.group) { group, mails in
                        VStack(alignment: .leading, spacing: SjelSpacing.s) {
                            HStack {
                                Text(group.rawValue).font(.headline).accessibilityAddTraits(.isHeader)
                                Spacer()
                                Text("\(mails.count)").font(.callout.monospacedDigit()).foregroundStyle(SjelText.secondary)
                            }
                            .padding(.horizontal, SjelSpacing.s)
                            SjelCard(spacing: 2, padding: SjelSpacing.xs) {
                                ForEach(mails) { mail in
                                    MailRow(mail: mail, saved: review.saved[mail.id], isWorking: review.working.contains(mail.id), isSelected: mail.id == review.selection) {
                                        review.selection = mail.id
                                        listFocused = true
                                    }
                                    .id(mail.id)
                                }
                            }
                        }
                    }
                }
                .padding(.leading, SjelSpacing.l)
                .padding(.vertical, SjelSpacing.l)
            }
            .scrollIndicators(.never)
            .onChange(of: review.selection) { _, id in
                if let id { withAnimation(SjelMotion.resolve(SjelMotion.state, reduceMotion: reduceMotion)) { scroll.scrollTo(id) } }
            }
        }
        .animation(SjelMotion.resolve(SjelMotion.open, reduceMotion: reduceMotion), value: review.order.map(\.id))
        .focusable()
        .focused($listFocused)
        .focusEffectDisabled()
        .onAppear { listFocused = true }
        // The detail fields must receive letters and arrows as editing keys.
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(characters: .init(charactersIn: "jkKaAtTeE"), phases: .down) { press in
            press.modifiers.isDisjoint(with: [.command, .control, .option]) ? handle(press.characters) : .ignored
        }
        .accessibilityLabel("Mails to review")
        .help("J and K move between messages. Escape returns here from a field.")
        .accessibilityHint("J and K or the arrow keys select a mail. T and E open a task or event form, or save the open form. A archives. Shift K keeps the mail.")
    }

    @ViewBuilder private var bar: some View {
        if let message = review.problem ?? review.message {
            let undo = review.pendingUndo
            let hint = review.problem == nil ? "" : (undo.map { " Undo applies to “\($0)”." } ?? "")
            SjelUndoBar(message + hint, isProblem: review.problem != nil, id: "sjel.mail.undo",
                        undo: undo == nil ? nil : { Task { await review.undo() } }, dismiss: review.dismiss)
                .disabled(review.isUndoing || !review.working.isEmpty)
        }
    }

    // MARK: Actions

    private func load() {
        Task {
            await review.load()
            if case .failed(.access) = review.phase { ConnectionSettings.shared.needsLogin() }
        }
    }

    private func move(_ offset: Int) -> KeyPress.Result {
        review.step(by: offset)
        return .handled
    }

    private func handle(_ key: String) -> KeyPress.Result {
        guard let mail = review.selected else { return .ignored }
        switch key {
        case "j": return move(1)
        case "k": return move(-1)
        case "K": review.keep(mail)
        case "a", "A": Task { await review.archive(mail) }
        case "t", "T": Task { await review.choose(.task) }
        case "e", "E": Task { await review.choose(.event) }
        default: return .ignored
        }
        return .handled
    }

    /// One entry in the Edit menu for the last step. Each undo registers the step before it.
    private func registerUndo() {
        undoManager?.removeAllActions(withTarget: review)
        guard let step = review.steps.last else { return }
        undoManager?.registerUndo(withTarget: review) { review in
            MainActor.assumeIsolated { _ = Task { await review.undo() } }
        }
        undoManager?.setActionName(step.name)
    }
}

/// A calm page with one button: before the first load, after the last mail and after a failure.
private struct MailStart: View {
    let symbol, title, text: String
    var detail: String?
    let button: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: SjelSpacing.l) {
            Image(systemName: symbol).font(.system(size: 40, weight: .light)).foregroundStyle(Color.accentColor).accessibilityHidden(true)
            VStack(spacing: SjelSpacing.s) {
                Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(text).foregroundStyle(SjelText.secondary)
                if let detail {
                    DisclosureGroup("Diagnostics") {
                        Text(detail).font(.callout.monospaced()).foregroundStyle(SjelText.secondary).textSelection(.enabled)
                    }
                }
            }
            .multilineTextAlignment(.center)
            Button(action: action) { Text(button).foregroundStyle(.primary) }
                .buttonStyle(.glass).controlSize(.large).keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("sjel.mail.load")
        }
        .padding(SjelSpacing.xl)
        .frame(width: 460)
        .sjelCardSurface()
    }
}

private struct MailRow: View {
    let mail: ReviewMail
    let saved: String?
    let isWorking, isSelected: Bool
    let select: () -> Void

    var body: some View {
        let kind = mail.suggestion?.kind ?? .none
        Button(action: select) {
            HStack(alignment: .top, spacing: SjelSpacing.s) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: mail.sender).font(.callout.weight(.semibold))
                        Spacer(minLength: SjelSpacing.s)
                        Text(PlanDate.label(mail.date, now: .now)).font(.footnote).foregroundStyle(SjelText.secondary).fixedSize()
                    }
                    HStack(spacing: SjelSpacing.s) {
                        Text(verbatim: mail.subject).font(.callout).foregroundStyle(SjelText.secondary)
                        Spacer(minLength: 0)
                        if isWorking { ProgressView().controlSize(.mini) }
                        else if saved != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        else if kind != .none { Image(systemName: kind.symbol).foregroundStyle(Color.accentColor) }
                    }
                }
                .lineLimit(1)
            }
            .padding(.horizontal, SjelSpacing.m)
            .padding(.vertical, SjelSpacing.s)
            .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.18)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: SjelRadius.card - SjelSpacing.xs, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(mail.sender), \(mail.subject)")
        .accessibilityValue(saved.map { "Saved as \($0)" } ?? (kind == .none ? mail.reason : "Suggested: \(kind.title)"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// One mail: its text, what it becomes, and the actions.
private struct MailDetail: View {
    @Bindable var review: MailReview
    let mail: ReviewMail
    let hour: Int
    let tripPage: (BookingTrip.ID) -> URL?
    let openPlanner: () -> Void
    /// Gives the keyboard back to the list after an action.
    let finish: () -> Void

    private var form: MailForm { review.forms[mail.id] ?? MailForm(mail) }
    private var saved: String? { review.saved[mail.id] }
    private var booked: AddedBooking? { review.booked[mail.id] }
    private var saveTitle: String {
        guard form.result == .booking else { return "Save \(form.result.title)" }
        return isTask ? "Save as Task" : "Add to Trip"
    }
    /// A booking that goes to no trip.
    private var isTask: Bool { form.result == .booking && review.home(mail) == .task }

    var body: some View {
        SjelForm(hour: hour) {
            Section { header; text }
            Section { result } header: { kinds } footer: { footnote }
        }
        .safeAreaBar(edge: .bottom) { actions }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Text(verbatim: mail.subject).font(.title2.weight(.semibold)).textSelection(.enabled).accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: mail.sender == mail.address ? mail.address : "\(mail.sender) · \(mail.address)").lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(mail.date.formatted(.dateTime.weekday().day().month().hour().minute())).fixedSize()
            }
            .font(.callout).foregroundStyle(SjelText.secondary)
            Label(mail.messageIds.count > 1 ? "\(mail.reason) · \(mail.messageIds.count) messages" : mail.reason, systemImage: "text.magnifyingglass")
                .font(.callout).foregroundStyle(SjelText.secondary)
                .help("Why \(sjelDisplayName) sorts it this way")
        }
        .padding(.vertical, SjelSpacing.xs)
    }

    /// `verbatim`, so nothing in a mail becomes a link or a style.
    @ViewBuilder private var text: some View {
        if mail.isHidden {
            Label("A login or a code. Open it in Gmail.", systemImage: "eye.slash").foregroundStyle(SjelText.secondary)
        } else if mail.preview.isEmpty {
            Text("This mail has no text.").foregroundStyle(SjelText.secondary)
        } else {
            Text(verbatim: mail.preview).lineSpacing(3).lineLimit(14).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Above the card, because chips are glass. Without room for the symbols, the names stay.
    @ViewBuilder private var kinds: some View {
        if saved == nil {
            ViewThatFits(in: .horizontal) {
                chips(symbols: true)
                chips(symbols: false)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Save this mail as")
            .help("In the list, press T for a task or E for an event. Press the same key to save the open form.")
        }
    }

    private func chips(symbols: Bool) -> some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: SjelSpacing.s) {
                ForEach(MailResult.allCases) { kind in
                    SjelChip(kind.title, systemImage: symbols ? kind.symbol : nil, size: .compact, isSelected: form.result == kind) { review.forms[mail.id]?.result = kind }
                        .accessibilityIdentifier("sjel.mail.result.\(kind.rawValue)")
                }
            }
        }
    }

    @ViewBuilder private var result: some View {
        if let saved {
            HStack {
                Label { Text(booked.map { "In the trip \($0.tripTitle)" } ?? "Saved as \(saved)") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                Spacer()
                if let booked, let page = tripPage(booked.tripID) {
                    Link("Open Trip", destination: page.appending(queryItems: [URLQueryItem(name: "item", value: booked.itemID)])).buttonStyle(.sjelLink)
                        .accessibilityIdentifier("sjel.mail.trip.open")
                }
            }
        } else {
            switch form.result {
            case .none: EmptyView()
            case .note: TextField("Note", text: note, axis: .vertical).lineLimit(1...5).accessibilityIdentifier("sjel.mail.note")
            case .booking:
                if !review.trips.isEmpty { MailTripPicker(home: home, choices: review.choices(mail), problem: review.missing(mail)) }
                if isTask { record } else { MailBookingRows(booking: booking, trip: review.trip(mail)) }
            default: record
            }
        }
    }

    /// The fields of the record that takes the mail.
    @ViewBuilder private var record: some View {
        TextField("Name", text: value { $0.name } set: { $0.name = $1 }, axis: .vertical).font(.body.weight(.semibold)).accessibilityIdentifier("sjel.mail.name")
        ForEach(form.result.fields) { field in
            RecordFieldRow(field: field, value: value { $0[field] } set: { $0[field] = $1 })
        }
    }

    @ViewBuilder private var footnote: some View {
        if isTask, saved == nil {
            HStack(spacing: SjelSpacing.xs) {
                Text(review.tripsProblem == nil ? "It waits as a task until you add it to a trip." : "The trips did not load, so it waits as a task.").help(review.tripsProblem ?? "")
                Button("Open Planner", action: openPlanner).buttonStyle(.sjelLink)
            }
            .font(.callout).foregroundStyle(SjelText.secondary)
        }
    }

    // MARK: Actions

    private var actions: some View {
        let canArchive = review.canArchive(mail), trashBlock = review.trashBlock(mail), isWorking = review.working.contains(mail.id)
        return HStack(spacing: SjelSpacing.s) {
            if saved == nil, form.result != .none {
                Button(saveTitle, systemImage: isTask ? MailResult.task.symbol : form.result.symbol) { act { await review.save(mail) } }
                    .buttonStyle(.glassProminent).disabled(!review.canSave(mail))
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("\(saveTitle) (⌘Return)")
                    .accessibilityIdentifier("sjel.mail.save")
            } else {
                Button("Archive", systemImage: "archivebox") { act { await review.archive(mail) } }
                    .buttonStyle(.glassProminent).disabled(!canArchive)
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("Archive in Gmail (A)")
                    .accessibilityIdentifier("sjel.mail.archive")
            }
            Button("Keep", systemImage: "tray") { act { review.keep(mail) } }.buttonStyle(.glass).disabled(isWorking)
                .help("Leave it in the inbox (⇧K)")
                .accessibilityIdentifier("sjel.mail.keep")
            Spacer()
            Link(destination: mail.link) { Label("Open in Gmail", systemImage: "arrow.up.right") }.buttonStyle(.glass)
            Menu("More", systemImage: "ellipsis") {
                Button(trashBlock == nil ? "Move to Trash" : "Move to Trash (\(trashBlock!))", systemImage: "trash") { act { await review.trash(mail) } }
                    .disabled(trashBlock != nil || isWorking)
            }
            .labelStyle(.iconOnly).menuIndicator(.hidden).buttonStyle(.glass).fixedSize()
        }
        .controlSize(.large)
        .padding(.horizontal, SjelSpacing.l + SjelSpacing.xs)
        .padding(.vertical, SjelSpacing.m)
    }

    private func act(_ action: @escaping @MainActor () async -> Void) {
        finish()
        Task { await action() }
    }

    private var home: Binding<MailForm.Home?> { Binding { review.home(mail) } set: { review.forms[mail.id]?.home = $0 } }
    private var booking: Binding<BookingDraft> { Binding { form.booking } set: { review.forms[mail.id]?.booking = $0 } }
    private var note: Binding<String> { Binding { form.note } set: { review.forms[mail.id]?.note = $0 } }
    private func value(_ get: @escaping (RecordDraft) -> String, set: @escaping (inout RecordDraft, String) -> Void) -> Binding<String> {
        Binding {
            form.draft.map(get) ?? ""
        } set: { new in
            guard var draft = review.forms[mail.id]?.draft else { return }
            set(&draft, new)
            review.forms[mail.id]?.draft = draft
        }
    }
}
