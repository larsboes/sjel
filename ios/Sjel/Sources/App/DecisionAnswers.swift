import Observation
import SjelKit
import SwiftUI

/// Answers a decision of the security scan from Needs You, and can take the answer back.
/// The Mac applies it when it next asks the homelab, which it does each hour while it is awake.
@MainActor @Observable
final class DecisionAnswers {
    struct Given {
        let decision: TodayFeed.Decision
        let answer: TodayFeed.Answer
    }

    /// The answer that **Undo** takes back.
    private(set) var last: Given?
    private(set) var problem: String?
    /// When each decision was answered, by its id. The homelab leaves it out of every later list.
    private var given: [String: Date] = [:]
    private var sending: Set<String> = []
    @ObservationIgnored private let control: DecisionControl?

    init(_ control: DecisionControl?) { self.control = control }

    /// The feed without the answered decisions that its list cannot know yet.
    func applied(to feed: TodayFeed?) -> TodayFeed? {
        guard let feed, !given.isEmpty else { return feed }
        return feed.hiding(decisions: Set(given.filter { feed.savedAt <= $0.value }.keys))
    }

    func canAnswer(_ decision: TodayFeed.Decision) -> Bool { control != nil && !sending.contains(decision.id) }

    func give(_ answer: TodayFeed.Answer, to decision: TodayFeed.Decision) async {
        guard await send(answer, to: decision) else { return }
        given[decision.id] = TodayClock.now()
        last = Given(decision: decision, answer: answer)
    }

    func undo() async {
        guard let last, await send(nil, to: last.decision) else { return }
        given[last.decision.id] = nil
        self.last = nil
    }

    func dismiss() { (last, problem) = (nil, nil) }

    /// False after a failure, which `problem` explains.
    private func send(_ answer: TodayFeed.Answer?, to decision: TodayFeed.Decision) async -> Bool {
        guard let control, sending.insert(decision.id).inserted else { return false }
        defer { sending.remove(decision.id) }
        do {
            try await control.send(answer, to: decision)
            problem = nil
            return true
        } catch {
            (last, problem) = (nil, error.localizedDescription)
            return false
        }
    }
}

/// The possible answers below a decision.
struct DecisionAnswerButtons: View {
    let decision: TodayFeed.Decision
    let answers: DecisionAnswers
    let refresh: () async -> Void

    var body: some View {
        HStack(spacing: SjelSpacing.s) {
            ForEach(decision.answers ?? []) { answer in
                Button(answer.label) {
                    Task {
                        await answers.give(answer, to: decision)
                        await refresh()
                    }
                }
                .buttonStyle(.glass)
                .accessibilityLabel("\(answer.label): \(decision.title)")
                .accessibilityHint(answer.effect)
                .accessibilityIdentifier("sjel.today.answer.\(answer.id)")
            }
        }
        .disabled(!answers.canAnswer(decision))
    }
}

/// What the last answer did, with **Undo**.
struct DecisionAnswerBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let answers: DecisionAnswers
    let refresh: () async -> Void

    var body: some View {
        Group {
            if let problem = answers.problem {
                SjelUndoBar(problem, isProblem: true, id: "sjel.today.undoAnswer", dismiss: answers.dismiss)
            } else if let last = answers.last {
                SjelUndoBar("\(last.answer.label): sent. The Mac applies it within the hour while it is awake.", id: "sjel.today.undoAnswer",
                            undo: { Task { await answers.undo(); await refresh() } }, dismiss: answers.dismiss)
            }
        }
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        .animation(reduceMotion ? nil : .smooth, value: answers.last?.decision.id)
        .sensoryFeedback(.success, trigger: answers.last?.decision.id) { _, new in new != nil }
    }
}
