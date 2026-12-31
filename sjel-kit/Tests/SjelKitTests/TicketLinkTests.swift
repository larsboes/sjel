import Foundation
import Testing
@testable import SjelKit

@Suite struct TicketLinkTests {
    private func link(_ path: String) -> TicketLink? {
        var parts = URLComponents(string: "sjel://ticket")!
        parts.queryItems = [URLQueryItem(name: "file", value: path)]
        return TicketLink(url: parts.url!)
    }

    /// The same address as in `web/src/lib/trips/ticket.test.ts`.
    @Test func readsTheLinkOfTheTripPage() throws {
        let url = try #require(URL(string: "sjel://ticket?file=Atlas%2FEvents%2FTrips%2FTickets%2F2031-05-01%20ZZ101%20%26%20more.pdf"))
        #expect(TicketLink(url: url)?.path == "Atlas/Events/Trips/Tickets/2031-05-01 ZZ101 & more.pdf")
        #expect(SjelRoute(url: url) == nil)
    }

    @Test(arguments: ["", "Areas/Papers/a.pdf", "Atlas/Events/Trips/Tickets/a.md", "Atlas/Events/Trips/../../../Areas/a.pdf",
                      "Atlas/Events/Trips/.hidden/a.pdf", "Atlas/Events/Trips//a.pdf", "/Atlas/Events/Trips/a.pdf", "Atlas/Events/Trips/.pdf"])
    func opensNothingElse(_ path: String) { #expect(link(path) == nil) }

    @Test func findsOnlyFilesInTheFolderOfTheTrips() throws {
        let vault = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: vault) }
        let trips = vault.appending(path: TripPlan.tripsFolder)
        try FileManager.default.createDirectory(at: trips, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: trips.appending(path: "a.pdf"))
        try Data("b".utf8).write(to: vault.appending(path: "b.pdf"))
        try FileManager.default.createSymbolicLink(at: trips.appending(path: "b.pdf"), withDestinationURL: vault.appending(path: "b.pdf"))
        #expect(try #require(link("Atlas/Events/Trips/a.pdf")).file(in: vault)?.lastPathComponent == "a.pdf")
        #expect(try #require(link("Atlas/Events/Trips/b.pdf")).file(in: vault) == nil)
        #expect(try #require(link("Atlas/Events/Trips/c.pdf")).file(in: vault) == nil)
    }
}
