import Foundation
import HomelabKit
import UserNotifications

/// Replaces the generic homelab alert ("New homelab alert") with the node's text.
/// The node keeps the text; this fetches it over Tailscale by the push's message ID.
/// Without an answer in time, iOS shows the generic alert.
/// `@unchecked`: the superclass is not Sendable. `lock` guards the mutable state.
final class NotificationService: UNNotificationServiceExtension, @unchecked Sendable {
    private let lock = NSLock()
    private var content: UNMutableNotificationContent?
    private var handler: ((UNNotificationContent) -> Void)?
    private var task: Task<Void, Never>?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let content = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        guard let reference = PushReference(userInfo: request.content.userInfo) else {
            contentHandler(content)
            return
        }
        lock.withLock {
            self.content = content
            handler = contentHandler
            task = Task { [self] in
                let message = await PushContent.resolve(reference)
                finish(title: message?.title, body: message?.body)
            }
        }
    }

    override func serviceExtensionTimeWillExpire() {
        lock.withLock { task?.cancel() }
        finish(title: nil, body: nil)
    }

    /// Delivers once: the first of the fetch and the time limit wins.
    private func finish(title: String?, body: String?) {
        let (content, handler) = lock.withLock {
            defer { self.content = nil; self.handler = nil }
            return (self.content, self.handler)
        }
        guard let content, let handler else { return }
        if let title { content.title = title }
        if let body { content.body = body }
        handler(content)
    }
}
