import Foundation
import SjelKit

/// The saved answer of the homelab for Today. It lies in the App Group, so that the app and its widgets share one copy.
extension SavedAnswer<TodayFeed> {
    /// - Parameter server: the web app's address, which `deploy.py` puts into the Info.plist of the app and of the widget.
    static func shared(_ server: URL) -> SavedAnswer<TodayFeed> {
        SavedAnswer(server: server, file: SjelWidgetStore.fileURL(fileName: "Today/\(server.host() ?? "app")-\(server.port ?? 443).json"))
    }
}
