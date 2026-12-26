import Foundation
import Testing
@testable import Sjel

enum AlbumPlanTests {
    @Test static func main() throws {
        let plan = try AlbumPlan(keep: ("  Hamburg  ", ["a", "b"]), hold: ("Hold", ["c"]))
        #expect(plan.albums == [.init(title: "Hamburg", assetIDs: ["a", "b"]), .init(title: "Hold", assetIDs: ["c"])])
        try plan.validateNoExistingTitles(["Other event"])
        expect(.existingAlbum("Hamburg")) { try plan.validateNoExistingTitles(["HÄMBURG"]) }
        let holdOnly = try AlbumPlan(keep: ("", []), hold: ("Photos for others", ["c"]))
        #expect(holdOnly.albums.count == 1 && holdOnly.albums[0].assetIDs == ["c"])
        let discardOnly = try AlbumPlan(keep: ("", []), hold: ("", []), discard: ("Review discards", ["d"]))
        #expect(discardOnly.albums == [.init(title: "Review discards", assetIDs: ["d"])])
        let all = try AlbumPlan(keep: ("Keep", ["a"]), hold: ("Hold", ["b"]), discard: ("Review discards", ["c"]))
        #expect(all.albums.count == 3)
        expect(.invalidSelection) {
            _ = try AlbumPlan(keep: ("Keep", ["a"]), hold: ("Hold", ["b"]), discard: ("Review discards", ["a"]))
        }
        expect(.invalidTitle) { _ = try AlbumPlan(keep: ("  ", ["a"]), hold: ("Hold", ["c"])) }
        expect(.invalidTitle) { _ = try AlbumPlan(keep: ("Name\nAnother", ["a"]), hold: ("", [])) }
        expect(.duplicateTitle) { _ = try AlbumPlan(keep: ("Hamburg", ["a"]), hold: ("HAMBURG", ["c"])) }
        expect(.invalidSelection) { _ = try AlbumPlan(keep: ("Hamburg", ["a"]), hold: ("Hold", ["a"])) }
        expect(.invalidSelection) { _ = try AlbumPlan(keep: ("Keep", []), hold: ("Hold", [])) }
        print("Passed album plan safety tests (no Photos access).")
    }

    private static func expect(_ expected: AlbumPlanError, _ body: () throws -> Void) {
        do {
            try body()
            preconditionFailure("Expected \(expected)")
        } catch {
            #expect(error as? AlbumPlanError == expected, "Unexpected error: \(error)")
        }
    }
}
