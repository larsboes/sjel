import Foundation

/// Tracks when cached Mac tool content was last loaded and formats a quiet tooltip suffix.
struct CachedLoadState: Sendable, Equatable {
    var lastLoadedAt: Date?
    var isRefreshing = false

    mutating func markLoaded(at date: Date = .now) {
        lastLoadedAt = date
        isRefreshing = false
    }

    func refreshHelp(_ action: String, shortcut: String = "⌘R", now: Date = .now) -> String {
        guard let lastLoadedAt else { return "\(action) (\(shortcut))" }
        let seconds = max(0, Int(now.timeIntervalSince(lastLoadedAt)))
        let age: String
        if seconds < 60 {
            age = "just now"
        } else if seconds < 3600 {
            age = "\(seconds / 60)m ago"
        } else {
            age = "\(seconds / 3600)h ago"
        }
        return "Updated \(age) · \(action) (\(shortcut))"
    }
}
