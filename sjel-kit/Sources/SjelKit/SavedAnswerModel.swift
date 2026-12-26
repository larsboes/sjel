import Foundation
import Observation

/// One answer of the web app for the screens: the copy at once, then the current one.
@MainActor @Observable
public final class SavedAnswerModel<Answer: HomelabAnswer> {
    /// It loads again when the last answer is older than this.
    public static var maxAge: TimeInterval { 5 * 60 }
    /// After a failure it asks again sooner, for example when the owner has turned on Tailscale.
    public static var retryAge: TimeInterval { 30 }

    public private(set) var answer: Answer?
    public private(set) var problem: HomelabFailure?
    /// True until the file on the device was read. Then nothing is known yet, which is not a problem.
    public private(set) var isStarting = true
    /// Whether this build knows the address of the homelab.
    public let hasServer: Bool

    @ObservationIgnored private let store: SavedAnswer<Answer>?
    @ObservationIgnored private var askedAt: Date?
    @ObservationIgnored private var running: Task<Void, Never>?

    public init(_ store: SavedAnswer<Answer>?) {
        self.store = store
        hasServer = store != nil
    }

    /// Reads only the file, so it takes no time that a person notices.
    public func start() async {
        guard isStarting else { return }
        let saved = await store?.saved()
        if answer == nil { answer = saved }
        isStarting = false
    }

    public func refreshIfOld(now: Date = .now) async {
        await start()
        if let askedAt, abs(now.timeIntervalSince(askedAt)) < (problem == nil ? Self.maxAge : Self.retryAge) { return }
        await refresh(now: now)
    }

    /// Two calls at the same time share one request.
    public func refresh(now: Date = .now) async {
        guard let store else { return }
        if running == nil {
            askedAt = now
            running = Task {
                do throws(HomelabFailure) {
                    answer = try await store.refresh()
                    problem = nil
                } catch {
                    // An answer that could not be saved still shows.
                    if error == .noAccess || error == .notSaved { answer = await store.saved() }
                    problem = error
                }
                running = nil
            }
        }
        await running?.value
    }
}
