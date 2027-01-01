import SwiftUI

/// The tasks that the owner goes through one after the other. An answer is saved in the background, so the next task never waits.
@MainActor @Observable
final class TaskSort {
    private struct Step {
        let id: String
        let index: Int
        let title: String
        /// Nil for a task that stays where it is.
        let work: Task<RecordBook.Done?, Never>?
    }
    private let book: RecordBook
    private let defaults: UserDefaults
    private var queue: [String]
    private var index = 0
    private var steps: [Step] = []
    private(set) var isUndoing = false

    init(_ book: RecordBook, tasks: [PlanTask], defaults: UserDefaults = .standard) {
        (self.book, self.defaults) = (book, defaults)
        let all = tasks.map(\.id), seen = Self.seen(defaults)
        // With nothing left, a new round has all of them.
        let left = all.filter { seen[$0] == nil }
        queue = left.isEmpty ? all : left
    }

    /// A task that is gone meanwhile has no question.
    var task: PlanTask? { queue.dropFirst(index).lazy.compactMap { [book] in book.record($0).flatMap { PlanTask($0) } }.first }
    var left: Int { queue.count - index }
    /// The last answer that can go back.
    var last: String? { steps.last?.title }

    func answer(_ move: PlanMove) {
        guard let task, !isUndoing else { return }
        index = queue[index...].firstIndex(of: task.id)!
        if move == .later { remember(task.id, true) }
        let work = move == .later ? nil : Task { [book] in await book.move([task], move) }
        steps.append(Step(id: task.id, index: index, title: task.title, work: work))
        index += 1
        guard let work else { return }
        Task {
            // The book says why it was not saved. The task comes again at the end.
            guard await work.value == nil else { return }
            steps.removeAll { $0.id == task.id && $0.work == work }
            queue.append(task.id)
        }
    }

    func undo() async {
        guard let step = steps.last, !isUndoing else { return }
        isUndoing = true
        defer { isUndoing = false }
        if let work = step.work {
            guard let done = await work.value, await book.undo(done) else { return }
        }
        remember(step.id, false)
        steps.removeLast()
        index = step.index
    }

    // MARK: What stayed under Later

    /// The days until this device asks again about a task that stayed. The web app has the same number.
    static let askAgain = 30.0
    private static let key = "sjel.tasks.sorted"

    private static func seen(_ defaults: UserDefaults) -> [String: Double] {
        let all = defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        return all.filter { Date.now.timeIntervalSince1970 - $0.value < askAgain * 86_400 }
    }
    private func remember(_ id: String, _ stays: Bool) {
        var seen = Self.seen(defaults)
        seen[id] = stays ? Date.now.timeIntervalSince1970 : nil
        defaults.set(seen, forKey: Self.key)
    }
}

/// One task of **Later** with an answer for each list, state and day. On the Mac the keys 1 to 9 answer.
struct TaskSortSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sort: TaskSort
    let book: RecordBook
    let goals: [SharedRecord]
    let hour: Int

    init(_ book: RecordBook, tasks: [PlanTask], goals: [SharedRecord], hour: Int, defaults: UserDefaults = .standard) {
        (self.book, self.goals, self.hour) = (book, goals, hour)
        _sort = State(initialValue: TaskSort(book, tasks: tasks, defaults: defaults))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: SjelSpacing.l) {
                    if let task = sort.task {
                        card(task).id(task.id).transition(reduceMotion ? .opacity : .push(from: .trailing))
                        answers
                    } else {
                        ContentUnavailableView("Everything Has Its Place", systemImage: "tray").frame(minHeight: 240)
                    }
                    if let problem = book.problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout).frame(maxWidth: .infinity, alignment: .leading) }
                    Button { Task { await sort.undo() } } label: {
                        HStack(spacing: SjelSpacing.s) {
                            Text("Undo").fontWeight(.semibold)
                            if let last = sort.last { Text(last).foregroundStyle(SjelText.secondary).lineLimit(1) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(sort.last == nil || sort.isUndoing)
                    .opacity(sort.last == nil ? 0 : 1)
                    .accessibilityIdentifier("sjel.sort.undo")
                }
                .padding(SjelSpacing.l)
                .animation(SjelMotion.resolve(SjelMotion.state, reduceMotion: reduceMotion), value: sort.task?.id)
            }
            .scrollBounceBehavior(.basedOnSize)
            .sjelBackdrop(hour: hour)
            .navigationTitle("Later")
            #if !os(macOS)
            .toolbarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { dismiss() }.accessibilityIdentifier("sjel.sort.close") } }
        }
        .sensoryFeedback(.success, trigger: book.last) { _, new in new != nil }
        #if os(macOS)
        .frame(width: 480, height: 560)
        #endif
    }

    private func card(_ task: PlanTask) -> some View {
        let words = task.record.fields["summary"]?.text?.nonEmpty ?? task.record.text
        let facts = [task.project, goals.first { $0.id == task.goal }?.name ?? "", task.minutes.map(sjelDuration) ?? ""].filter { !$0.isEmpty }
        let similar = (book.similar[task.id] ?? []).compactMap { book.record($0)?.name }
        return VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Text("\(sort.left) left").font(.subheadline.monospacedDigit()).foregroundStyle(SjelText.secondary)
            Text(task.title).font(.title2.weight(.semibold)).accessibilityIdentifier("sjel.sort.title")
            if !facts.isEmpty { Text(facts.joined(separator: " · ")).font(.subheadline).foregroundStyle(SjelText.secondary) }
            if !words.isEmpty { Text(words).lineLimit(4) }
            if !similar.isEmpty { Text("Similar: \(similar.joined(separator: ", "))").font(.subheadline) }
        }
        .padding(SjelSpacing.l)
        // One height for most tasks, so the answers stay under the finger.
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .topLeading)
        .sjelTileSurface()
        .accessibilityElement(children: .combine)
    }

    private var answers: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: SjelSpacing.s), count: typeSize.isAccessibilitySize ? 1 : 3), spacing: SjelSpacing.s) {
            ForEach(Array(PlanMove.allCases.enumerated()), id: \.element) { number, move in
                Button { sort.answer(move) } label: {
                    HStack(spacing: SjelSpacing.xs) {
                        Text(move.title).lineLimit(1).minimumScaleFactor(0.8)
                        #if os(macOS)
                        Text("\(number + 1)").font(.footnote).foregroundStyle(SjelText.secondary).accessibilityHidden(true)
                        #endif
                    }
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, SjelSpacing.s)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(.capsule)
                    .sjelGlass(.regular.interactive(), in: .capsule)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(number + 1)")), modifiers: [])
                .disabled(sort.isUndoing)
                .accessibilityIdentifier("sjel.sort.\(move.rawValue)")
            }
        }
    }
}
