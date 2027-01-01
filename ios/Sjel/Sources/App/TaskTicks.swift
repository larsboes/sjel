import Foundation
import Observation
import RoomsKit
import SjelKit
import SwiftUI

/// Today keeps the undo for its own tick even if another screen makes a later change.
@MainActor @Observable
final class TaskTicks {
    struct Finished {
        let task: TodayFeed.Task
        enum Previous {
            case note(TaskNoteEdit.Fields)
            case record(RecordBook.Done)
        }
        let previous: Previous
    }

    /// The change that **Undo** takes back.
    private(set) var last: Finished?
    private(set) var problem: String?
    /// When each task was finished, by its id.
    private var finished: [String: Date] { didSet { defaults.set(finished, forKey: Self.key) } }
    /// One write at a time for each task.
    private var writing: Set<String> = []

    /// A list measured this long after the change has it. The note goes through iCloud and the Mac first.
    static let travelTime: TimeInterval = 30 * 60
    private static let key = "sjel.today.finishedTasks"
    private static let done = ["status": "done"]
    @ObservationIgnored private let defaults: UserDefaults
    /// The tasks of the web app. They need no vault.
    private let book: RecordBook?

    init(defaults: UserDefaults = .standard, book: RecordBook? = nil) {
        (self.defaults, self.book) = (defaults, book)
        finished = defaults.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
    }

    /// The feed without the finished tasks that its list cannot know yet.
    func applied(to feed: TodayFeed?) -> TodayFeed? {
        guard let feed else { return feed }
        let measured = feed.tasks.at ?? feed.savedAt
        let notes = Set(finished.filter { measured < $0.value + Self.travelTime }.keys)
        // The copy on this iPhone knows a tick before the homelab does.
        let records = Set((feed.tasks.items ?? []).filter { task in task.record.flatMap { book?.record($0) }.flatMap { PlanTask($0) }.map { !$0.state.isActive } ?? false }.map(\.id))
        let hidden = notes.union(records)
        return hidden.isEmpty ? feed : feed.hiding(tasks: hidden)
    }

    /// It has a circle.
    func knows(_ task: TodayFeed.Task, in vault: Vault) -> Bool { (book != nil && task.record != nil) || (vault.root != nil && task.note != nil) }
    func canFinish(_ task: TodayFeed.Task, in vault: Vault) -> Bool { knows(task, in: vault) && !writing.contains(task.id) }

    func finish(_ task: TodayFeed.Task, in vault: Vault, now: Date = TodayClock.now()) async {
        guard canFinish(task, in: vault) else { return }
        if let id = task.record, let book { return await finish(task, id: id, in: book) }
        guard let note = task.note else { return }
        guard let previous = await write(Self.done, expecting: ["status": task.doing ? "doing" : "open"], note: note, id: task.id, vault: vault) else { return }
        // Older entries have reached the homelab long ago.
        finished = finished.filter { now.timeIntervalSince($0.value) < 7 * 86_400 }
        finished[task.id] = now
        last = Finished(task: task, previous: .note(previous))
    }

    private func finish(_ task: TodayFeed.Task, id: String, in book: RecordBook) async {
        guard writing.insert(task.id).inserted else { return }
        defer { writing.remove(task.id) }
        if book.record(id) == nil { await book.open() }
        guard let known = book.record(id).flatMap({ PlanTask($0) }) else { return (last, problem) = (nil, "This task is not on this iPhone yet. Try again with a connection.") }
        let change = await book.move([known], .done)
        last = change.map { Finished(task: task, previous: .record($0)) }
        problem = book.problem
    }

    func undo(in vault: Vault) async {
        guard let last else { return }
        switch last.previous {
        case .record(let change):
            self.last = nil
            await book?.undo(change)
            problem = book?.problem
        case .note(let previous):
            guard let note = last.task.note else { return }
            guard await write(previous, expecting: Self.done, note: note, id: last.task.id, vault: vault) != nil else { return }
            finished[last.task.id] = nil
            self.last = nil
        }
    }

    func dismiss() { (last, problem) = (nil, nil) }

    /// The replaced values, or nil after a failure, which `problem` explains.
    private func write(_ changes: TaskNoteEdit.Fields, expecting expected: TaskNoteEdit.Fields, note: String, id: String, vault: Vault) async -> TaskNoteEdit.Fields? {
        guard let root = vault.root, writing.insert(id).inserted else { return nil }
        defer { writing.remove(id) }
        do {
            // iCloud can first have to load the note.
            let previous = try await Task.detached(priority: .userInitiated) {
                try Vault.withAccess(root: root) { try TaskNoteEdit.apply(changes, expecting: expected, to: $0.appending(path: note)) }
            }.value
            problem = nil
            return previous
        } catch {
            (last, problem) = (nil, error.localizedDescription)
            return nil
        }
    }
}

/// A task with a circle that finishes it. Without the vault or a known note there is no circle.
struct TaskTickRow<Content: View>: View {
    @Environment(Vault.self) private var vault
    let task: TodayFeed.Task
    let ticks: TaskTicks
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: SjelSpacing.xs) {
            if ticks.knows(task, in: vault) {
                Button { Task { await ticks.finish(task, in: vault) } } label: {
                    Image(systemName: "circle").font(.title3).foregroundStyle(SjelText.secondary)
                        .frame(width: 44, height: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(SjelPress())
                .disabled(!ticks.canFinish(task, in: vault))
                .accessibilityLabel("Finish \(task.title)")
                .accessibilityIdentifier("sjel.today.tick.\(task.title)")
            }
            content
        }
    }
}

/// What the last tick did, with **Undo**.
struct TaskTickBar: View {
    @Environment(Vault.self) private var vault
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let ticks: TaskTicks

    var body: some View {
        Group {
            if let problem = ticks.problem {
                SjelUndoBar(problem, isProblem: true, id: "sjel.today.undoTick", dismiss: ticks.dismiss)
            } else if let last = ticks.last {
                SjelUndoBar("Done: \(last.task.title)", id: "sjel.today.undoTick", undo: { Task { await ticks.undo(in: vault) } }, dismiss: ticks.dismiss)
            }
        }
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        .animation(reduceMotion ? nil : .smooth, value: ticks.last?.task.id)
        .sensoryFeedback(.success, trigger: ticks.last?.task.id) { _, new in new != nil }
    }
}
