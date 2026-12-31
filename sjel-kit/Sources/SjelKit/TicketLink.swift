import Foundation

/// `sjel://ticket?file=<path>`: the PDF of a ticket in the vault. The trip page of the web app has the link, and the app on the
/// device opens the file, so the homelab needs no copy. It is no place in Sjel, so `SjelRoute` does not have it.
/// `web/src/lib/trips/ticket.ts` writes the link with the same rule for the path.
public struct TicketLink: Equatable, Sendable {
    /// Relative to the vault.
    public let path: String

    /// Nil for another link, and for a file that is not a PDF of a trip. Any app can send a link, so nothing else in the vault opens.
    public init?(url: URL) {
        guard url.scheme?.lowercased() == SjelRoute.scheme, url.host()?.lowercased() == "ticket",
              let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "file" })?.value,
              path.hasPrefix(TripPlan.tripsFolder + "/"), path.lowercased().hasSuffix(".pdf"),
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") })
        else { return nil }
        self.path = path
    }

    /// The file, or nil when the vault on this device does not have it. A link in the vault must not lead out of the folder of the trips.
    public func file(in vault: URL) -> URL? {
        let file = vault.appending(path: path).resolvingSymlinksInPath()
        let folder = vault.appending(path: TripPlan.tripsFolder, directoryHint: .isDirectory).resolvingSymlinksInPath()
        guard file.pathComponents.starts(with: folder.pathComponents), FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }

    public var missing: String { "\((path as NSString).lastPathComponent) is not in the vault on this device. It can still be on its way through iCloud." }
}
