import SwiftUI

/// The page of Sjel in the share sheet: what it is, its name, and for an event Go, Maybe or Not. Pictures go to the board.
public struct SharedItemSheet: View {
    struct Picture: Identifiable {
        let id = UUID()
        let picture: SharedPicture
    }
    enum Phase: Equatable { case editing, saving, done(String, symbol: String) }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var kind = SharedItem.Kind.reading
    @State private var reason = ""
    @State private var text: String
    /// The name that the page has. Other words are the owner's.
    @State private var pageName: String
    @State private var found: EventPageReader.Found?
    @State private var verdict: PlanEvent.Verdict?
    @State private var phase = Phase.editing
    @State private var problem: String?
    @State private var id = UUID()
    let link: URL?
    /// Each picture is a pin of its own, with an ID that stays for a second try.
    let pictures: [Picture]
    let hour: Int
    let reader: EventPageReader
    let save: @Sendable (SharedItem, SharedPicture?) async throws -> SharedItemQueue.Outcome
    let close: () -> Void

    /// - Parameter text: the words that were shared, or the title of the page.
    public init(text: String, link: URL?, pictures: [SharedPicture] = [], hour: Int, reader: EventPageReader = EventPageReader(),
                save: @escaping @Sendable (SharedItem, SharedPicture?) async throws -> SharedItemQueue.Outcome, close: @escaping () -> Void) {
        _text = State(initialValue: text)
        _pageName = State(initialValue: text)
        if !pictures.isEmpty { _kind = State(initialValue: .board) } else if link == nil { _kind = State(initialValue: .task) }
        self.pictures = pictures.map { Picture(picture: $0) }
        (self.link, self.hour, self.reader, self.save, self.close) = (link, hour, reader, save, close)
    }

    private var item: SharedItem {
        SharedItem(id: id, kind: kind, text: text, isTyped: link == nil || text != pageName, link: link, values: found?.values ?? [:], verdict: verdict, reason: reason)
    }
    private var hasPictures: Bool { !pictures.isEmpty }
    /// A picture or a link for Reading needs no extra words.
    private var isEmpty: Bool { !hasPictures && kind != .reading && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var loadingEvent: Bool { kind == .event && link != nil && found == nil }

    private var saveButton: some View {
        Button("Save", action: submit).disabled(isEmpty || phase == .saving).accessibilityIdentifier("sjel.share.save")
    }

    public var body: some View {
        NavigationStack {
            Group { if case .done(let words, let symbol) = phase { done(words, symbol) } else { form } }
                .navigationTitle("Add to Sjel")
                #if os(macOS)
                .safeAreaInset(edge: .bottom) {
                    if case .done = phase {} else {
                        HStack {
                            Spacer()
                            Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                            saveButton.keyboardShortcut(.defaultAction)
                        }
                        .padding(SjelSpacing.l)
                    }
                }
                #else
                .toolbar {
                    if case .done = phase {} else {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) }
                        ToolbarItem(placement: .confirmationAction) { saveButton }
                    }
                }
                .toolbarTitleDisplayMode(.inline)
                #endif
                .sjelBackdrop(hour: hour)
        }
        .task(id: kind) { if loadingEvent { await read() } }
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                if hasPictures { previews } else {
                    ScrollView(.horizontal) {
                        GlassEffectContainer {
                            HStack(spacing: SjelSpacing.s) {
                                ForEach(SharedItem.Kind.allCases.filter { $0 != .reading || link != nil }) { one in
                                    SjelChip(one.title, systemImage: one.symbol, isSelected: kind == one) { kind = one; problem = nil }.accessibilityIdentifier("sjel.share.\(one.rawValue)")
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                }
                VStack(alignment: .leading, spacing: SjelSpacing.s) {
                    TextField(hasPictures ? "Why, in one line" : kind == .reading ? "Title (optional)" : "Name", text: $text, axis: .vertical).textFieldStyle(.plain).font(.title2.weight(.semibold)).lineLimit(1...5).accessibilityIdentifier("sjel.share.name")
                    HStack(spacing: SjelSpacing.s) {
                        if loadingEvent { ProgressView().controlSize(.small) }
                        Text(loadingEvent ? "Reading the page" : detail).font(.subheadline).foregroundStyle(SjelText.secondary).lineLimit(2)
                    }
                    .frame(minHeight: 22)
                    if kind == .reading {
                        Divider()
                        TextField("Why save this? (optional)", text: $reason, axis: .vertical)
                            .textFieldStyle(.plain).lineLimit(1...4).accessibilityIdentifier("sjel.share.reason")
                    }
                }
                .padding(SjelSpacing.l).frame(maxWidth: .infinity, alignment: .leading).sjelTileSurface()
                if kind == .event {
                    VStack(alignment: .leading, spacing: SjelSpacing.s) {
                        Text("Go or not? You can also decide later.").font(.subheadline).foregroundStyle(SjelText.secondary)
                        GlassEffectContainer {
                            HStack(spacing: SjelSpacing.s) {
                                ForEach(PlanEvent.Verdict.allCases) { one in
                                    SjelChip(one.title, systemImage: one.symbol, isSelected: verdict == one) { verdict = verdict == one ? nil : one }
                                        .accessibilityIdentifier("sjel.share.\(one.rawValue)")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, SjelSpacing.xs)
                    .transition(.opacity)
                }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.subheadline).padding(.horizontal, SjelSpacing.xs) }
            }
            .padding(SjelSpacing.l)
            .animation(reduceMotion ? nil : .smooth, value: kind)
            .animation(reduceMotion ? nil : .smooth, value: loadingEvent)
        }
        .scrollBounceBehavior(.basedOnSize)
        .disabled(phase == .saving)
    }

    @ViewBuilder private var previews: some View {
        Group {
            if pictures.count == 1 { preview(pictures[0]) } else {
                ScrollView(.horizontal) {
                    HStack(spacing: SjelSpacing.m) { ForEach(pictures) { preview($0).frame(width: 150) } }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
        }
        .accessibilityElement()
        .accessibilityLabel(pictures.count == 1 ? "One picture" : "\(pictures.count) pictures")
    }

    private func preview(_ one: Picture) -> some View {
        Color.clear.frame(maxWidth: .infinity).frame(height: 240)
            .overlay { one.picture.preview?.resizable().scaledToFill() }
            .clipShape(.rect(cornerRadius: SjelRadius.card))
    }

    /// The day, the place and the price of an event, or the day of a task. Else the site.
    private var detail: String {
        if hasPictures { return pictures.count == 1 ? "Goes to your board. You can place it there." : "\(pictures.count) pictures go to your board." }
        if kind == .reading, let link { return link.absoluteString }
        let item = item, record = SharedRecord(id: "", name: item.name, revision: "", fields: item.values)
        let site = link?.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? ""
        let known = kind == .event ? PlanEvent(record).detail(.now) : PlanTask(record).flatMap { task in
            (task.remindAt ?? task.due).map { PlanDate.label($0, now: .now) + (task.remindAt == nil ? "" : ", \(PlanDate.text(time: $0))") }
        } ?? ""
        return known.isEmpty ? site : known
    }

    private func done(_ words: String, _ symbol: String) -> some View {
        VStack(spacing: SjelSpacing.m) {
            Image(systemName: symbol).font(.system(size: 52)).foregroundStyle(Color.accentColor).accessibilityHidden(true)
            Text(words).font(.headline).multilineTextAlignment(.center)
        }
        .padding(SjelSpacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("sjel.share.done")
    }

    private func read() async {
        guard let link, !hasPictures, found == nil else { return }
        // A page that does not answer still has its address, and the owner can name it.
        let page = (try? await reader.read(link)) ?? EventPageReader.Found()
        guard !Task.isCancelled else { return }
        if text == pageName, !page.name.isEmpty { (text, pageName) = (page.name, page.name) }
        found = page
    }

    private func submit() {
        guard !isEmpty, phase != .saving else { return }
        (phase, problem) = (.saving, nil)
        let items: [(SharedItem, SharedPicture?)] = hasPictures ? pictures.map { (SharedItem(id: $0.id, picture: $0.picture, why: text), $0.picture) } : [(item, nil)]
        Task {
            do {
                // All at once, so without a connection ten pictures wait no longer than one.
                let outcome = try await withThrowingTaskGroup(of: SharedItemQueue.Outcome.self) { [save] group in
                    for (item, picture) in items { group.addTask { try await save(item, picture) } }
                    var last = SharedItemQueue.Outcome.saved
                    for try await one in group where last != .waiting { last = one }
                    return last
                }
                let (words, symbol) = switch outcome {
                case .saved: ("Saved", "checkmark.circle")
                case .known(let name): ("Already in Sjel: \(name)", "checkmark.circle")
                case .waiting: ("Saved on this device. Open Sjel when connected to send it.", "clock")
                }
                withAnimation(reduceMotion ? nil : .smooth) { phase = .done(words, symbol: symbol) }
                try? await Task.sleep(for: outcome == .saved ? .seconds(0.9) : .seconds(2.4))
                close()
            } catch { (phase, problem) = (.editing, error.localizedDescription) }
        }
    }
}

/// The share sheet is gone when the server refuses an offline save. Keep the decision here.
public struct ReadingRefusals: View {
    let queue: SharedItemQueue
    let store: RecordStore
    @State private var refusal: SharedItemQueue.Refusal?
    @State private var problem: String?
    @State private var sending = false
    @State private var confirming = false

    public init(queue: SharedItemQueue = SharedItemQueue(), store: RecordStore) {
        self.queue = queue
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if let refusal {
                Label("Couldn’t save \(refusal.item.name)", systemImage: "exclamationmark.triangle").font(.headline).lineLimit(2)
                Text(problem ?? refusal.message).font(.subheadline)
                HStack {
                    Button("Try Again") { retry(refusal) }
                    Button("Discard", role: .destructive) { confirming = true }
                        .confirmationDialog("Discard this local copy?", isPresented: $confirming) {
                            Button("Discard", role: .destructive) { discard(refusal) }
                        }
                }
                .disabled(sending)
            }
        }
        .padding(refusal == nil ? 0 : SjelSpacing.m)
        .onAppear { refusal = queue.refusals().first }
        .onReceive(NotificationCenter.default.publisher(for: SharedItemQueue.readingRefused)) { _ in
            if refusal == nil { refusal = queue.refusals().first }
        }
    }

    private func retry(_ refusal: SharedItemQueue.Refusal) {
        sending = true
        Task {
            defer { sending = false }
            do {
                if try await queue.send(refusal.item, to: store, keepsOutbox: true) == .waiting {
                    problem = "Still offline. Try again when connected."
                } else { discard(refusal) }
            } catch { problem = error.localizedDescription }
        }
    }

    private func discard(_ refusal: SharedItemQueue.Refusal) {
        do {
            try queue.discard(refusal)
            self.refusal = queue.refusals().first
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}

private extension SharedPicture {
    var preview: Image? {
        #if os(macOS)
        NSImage(data: small).map(Image.init(nsImage:))
        #else
        UIImage(data: small).map(Image.init(uiImage:))
        #endif
    }
}
