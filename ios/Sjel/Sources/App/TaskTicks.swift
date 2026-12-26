import Foundation
import Observation
import RoomsKit
import SjelKit
import SwiftUI

/// Finishes a task on Today: writes `status: done` into its note in the vault, and can take that back.
/// The homelab learns it minutes later from the vault, so the task stays hidden here until then.
@MainActor @Observable
final class TaskTicks {
    struct Finished {
        let task: TodayFeed.Task
        let previous: TaskNoteEdit.Fields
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        finished = defaults.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
    }

    /// The feed without the finished tasks that its list cannot know yet.
    func applied(to feed: TodayFeed?) -> TodayFeed? {
        guard let feed, !finished.isEmpty else { return feed }
        let measured = feed.tasks.at ?? feed.savedAt
        return feed.hiding(tasks: Set(finished.filter { measured < $0.value + Self.travelTime }.keys))
    }

    func canFinish(_ task: TodayFeed.Task, in vault: Vault) -> Bool { vault.root != nil && task.note != nil && !writing.contains(task.id) }

    func finish(_ task: TodayFeed.Task, in vault: Vault, now: Date = TodayClock.now()) async {
        guard let note = task.note, canFinish(task, in: vault) else { return }
        guard let previous = await write(Self.done, expecting: ["status": task.doing ? "doing" : "open"], note: note, id: task.id, vault: vault) else { return }
        // Older entries have reached the homelab long ago.
        finished = finished.filter { now.timeIntervalSince($0.value) < 7 * 86_400 }
        finished[task.id] = now
        last = Finished(task: task, previous: previous)
    }

    func undo(in vault: Vault) async {
        guard let last, let note = last.task.note else { return }
        guard await write(last.previous, expecting: Self.done, note: note, id: last.task.id, vault: vault) != nil else { return }
        finished[last.task.id] = nil
        self.last = nil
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
            if vault.root != nil, task.note != nil {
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
