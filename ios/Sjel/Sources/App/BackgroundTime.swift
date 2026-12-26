import UIKit

/// Time to finish work after the app goes to the background. It ends once: with `end()`, or when iOS takes the time back.
/// iOS terminates an app that does not give it back. Work that is still open then waits until iOS continues the app.
@MainActor
final class BackgroundTime {
    typealias Begin = (String, @escaping @MainActor @Sendable () -> Void) -> UIBackgroundTaskIdentifier

    private var task = UIBackgroundTaskIdentifier.invalid
    private let finish: (UIBackgroundTaskIdentifier) -> Void

    init(
        _ name: String,
        begin: Begin = { UIApplication.shared.beginBackgroundTask(withName: $0, expirationHandler: $1) },
        finish: @escaping (UIBackgroundTaskIdentifier) -> Void = { UIApplication.shared.endBackgroundTask($0) }
    ) {
        self.finish = finish
        task = begin(name) { self.end() }
    }

    func end() {
        guard task != .invalid else { return }
        finish(task)
        task = .invalid
    }
}
