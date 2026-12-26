import SwiftUI

/// The jobs of the queue for both apps: what failed first, then running, waiting and finished ones.
/// A job opens in place, one at a time. Retry and Cancel ask first and need live data. It loads again while it is on the screen.
public struct HomelabQueueList: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let queue: SavedAnswerModel<HomelabQueue>
    let control: QueueControl?

    @State private var open: String?
    @State private var showsFinished = false
    @State private var asks: (action: HomelabQueue.Action, job: HomelabQueue.Job)?
    @State private var sending = false
    @State private var message: String?
    @State private var sent = 0

    /// The queue calls its answer live for 30 seconds.
    private static let interval = Duration.seconds(10)

    public init(queue: SavedAnswerModel<HomelabQueue>, control: QueueControl?) { (self.queue, self.control) = (queue, control) }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { context in
            // The date of the timeline can be older than the last answer, which would then not count as live.
            let now = max(context.date, .now), answer = queue.answer
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                AnswerLine(model: queue)
                if let message {
                    Label(message, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.primary).accessibilityIdentifier("sjel.homelab.message")
                }
                if let answer { jobs(answer, now: now) } else if queue.isStarting || queue.problem == nil && queue.hasServer {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, SjelSpacing.xl)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Loads while the list is open, and stops when it closes.
        .task {
            await queue.start()
            while !Task.isCancelled {
                await queue.refresh()
                try? await Task.sleep(for: Self.interval)
            }
        }
        .confirmationDialog(question, isPresented: Binding { asks != nil } set: { if !$0 { asks = nil } }, titleVisibility: .visible, presenting: asks) { asked in
            Button(asked.action == .retry ? "Retry Job" : "Cancel Job", role: asked.action == .cancel ? .destructive : nil) { send(asked.action, asked.job) }
            Button("Keep It", role: .cancel) {}
        }
        .sensoryFeedback(.success, trigger: sent)
    }

    private var question: String {
        guard let asks else { return "" }
        return asks.action == .retry ? "Run \(asks.job.title) of \(asks.job.project) again?" : "Cancel \(asks.job.title) of \(asks.job.project)?"
    }

    @ViewBuilder private func jobs(_ answer: HomelabQueue, now: Date) -> some View {
        let groups = answer.groups(now: now), isLive = answer.isLive(now: now)
        if !groups.failed.isEmpty { group("Failed", groups.failed, answer, now: now) }
        if !groups.running.isEmpty { group(isLive ? "Running" : "Was running", groups.running, answer, now: now) }
        if !groups.waiting.isEmpty { group(isLive ? "Waiting" : "Was waiting", groups.waiting, answer, now: now) }
        if groups.failed.isEmpty, groups.running.isEmpty, groups.waiting.isEmpty {
            SjelGroup { SjelGroupLine("No open jobs", systemImage: "checkmark") }
        }
        if !groups.finished.isEmpty {
            SjelGroup {
                Button { withAnimation(motion) { showsFinished.toggle() } } label: {
                    HStack {
                        SjelGroupLine("Finished", systemImage: "checkmark", value: "\(groups.finished.count)")
                        SjelFold(isOpen: showsFinished)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityValue(showsFinished ? "Open" : "Closed")
                .accessibilityIdentifier("sjel.homelab.finished")
                if showsFinished { ForEach(groups.finished.prefix(20)) { row($0, answer, now: now) } }
            }
        }
    }

    private func group(_ title: String, _ jobs: [HomelabQueue.Job], _ answer: HomelabQueue, now: Date) -> some View {
        SjelGroup(title) { ForEach(jobs) { row($0, answer, now: now) } }
    }

    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.35) }

    private func row(_ job: HomelabQueue.Job, _ answer: HomelabQueue, now: Date) -> some View {
        JobRow(job: job, queue: answer, now: now, isOpen: open == job.id, isSending: sending,
               toggle: { withAnimation(motion) { open = open == job.id ? nil : job.id } }, ask: { asks = ($0, job) })
    }

    private func send(_ action: HomelabQueue.Action, _ job: HomelabQueue.Job) {
        guard let control, let answer = queue.answer, !sending else { return }
        sending = true
        message = nil
        Task {
            do throws(QueueControl.Problem) {
                try await control.send(action, job, in: answer)
                sent += 1
            } catch { message = error.localizedDescription }
            // The list shows what really happened, also after an uncertain answer.
            await queue.refresh()
            sending = false
        }
    }
}

/// One job: its kind, project and state. Open, it shows the reason, the machine and what the owner can do.
private struct JobRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let job: HomelabQueue.Job
    let queue: HomelabQueue
    let now: Date
    let isOpen: Bool
    let isSending: Bool
    let toggle: () -> Void
    let ask: (HomelabQueue.Action) -> Void

    var body: some View {
        let text = queue.text(for: job, now: now), isLive = queue.isLive(now: now), isOver = job.endedAt != nil
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Button(action: toggle) {
                // At the largest sizes the symbol stands above the words, which then have the whole width.
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: SjelSpacing.xs)) : AnyLayout(HStackLayout(spacing: SjelSpacing.m))
                layout {
                    HStack {
                        mark(isLive: isLive).frame(minWidth: 26)
                        if typeSize.isAccessibilitySize {
                            Spacer(minLength: 0)
                            SjelFold(isOpen: isOpen)
                        }
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(job.title).font(.body.weight(.medium)).foregroundStyle(.primary)
                        // An old copy cannot say how long a job still takes.
                        Text([job.project, isLive || isOver ? text.main : nil].compactMap(\.self).joined(separator: " · "))
                            .font(.subheadline.monospacedDigit()).foregroundStyle(SjelText.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    if !typeSize.isAccessibilitySize {
                        Spacer(minLength: 0)
                        SjelFold(isOpen: isOpen)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(SjelPress())
            .accessibilityElement(children: .combine)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityIdentifier("sjel.job.\(job.id)")
            if isOpen { details(more: isLive || isOver ? text.more : "").padding(.bottom, SjelSpacing.s).transition(.opacity) }
        }
    }

    @ViewBuilder private func mark(isLive: Bool) -> some View {
        if job.state == "queued" {
            Image(systemName: "clock").foregroundStyle(SjelText.secondary).accessibilityHidden(true)
        } else if job.endedAt == nil {
            if isLive, let progress = queue.progress(of: job, now: now) {
                ProgressRing(value: progress)
            } else {
                Image(systemName: "gearshape.2").foregroundStyle(Color.accentColor).accessibilityHidden(true)
            }
        } else if ["failed", "timeout", "interrupted"].contains(job.state) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Failed")
        } else {
            Image(systemName: job.state == "passed" ? "checkmark" : "xmark").foregroundStyle(SjelText.secondary).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func details(more: String) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if !job.reason.isEmpty { Text(job.reason).font(.body) }
            let facts = [more, job.submittedAt.map { "sent \($0.formatted(date: .omitted, time: .shortened))" }].compactMap(\.self).filter { !$0.isEmpty }
            if !facts.isEmpty { Text(facts.joined(separator: ", ")).font(.subheadline).foregroundStyle(SjelText.secondary) }
            ForEach(queue.actions(for: job, now: now), id: \.self) { action in
                Button(action == .retry ? "Retry" : "Cancel Job", systemImage: action == .retry ? "arrow.clockwise" : "xmark") { ask(action) }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .disabled(isSending)
                    .accessibilityIdentifier("sjel.job.\(action.rawValue)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// On the iPhone a circular `ProgressView` is always a spinner, also with a value.
private struct ProgressRing: View {
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 20
    let value: Double

    var body: some View {
        Circle().stroke(Color.accentColor.opacity(0.2), lineWidth: 3)
            .overlay { Circle().trim(from: 0, to: value).stroke(Color.accentColor, style: .init(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90)) }
            .frame(width: size, height: size)
            .accessibilityElement()
            .accessibilityLabel("\(Int(value * 100)) percent")
    }
}

/// Says once why an answer is missing, and how old the copy is.
public struct AnswerLine<Answer: HomelabAnswer>: View {
    let model: SavedAnswerModel<Answer>

    public init(model: SavedAnswerModel<Answer>) { self.model = model }

    public var body: some View {
        let age = model.answer.map { "As of \($0.savedAt.formatted(date: Calendar.current.isDateInToday($0.savedAt) ? .omitted : .abbreviated, time: .shortened))." }
        let text = [model.problem?.localizedDescription ?? (model.hasServer ? nil : "This build has no homelab address."), age].compactMap(\.self)
        // Until the first answer comes, a recent copy is not worth a word.
        if model.problem != nil || !model.hasServer || model.answer?.isOld() == true {
            Text(text.joined(separator: " ")).font(.subheadline).foregroundStyle(SjelText.secondary)
                .padding(.horizontal, SjelSpacing.xs).accessibilityIdentifier("sjel.answer.age")
        }
    }
}
