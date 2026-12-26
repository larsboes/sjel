import CoreGraphics
import Foundation
@testable import PhotoReviewKit
import XCTest

final class ReviewDryRunTests: XCTestCase {
    func testRendersLocalContactSheetWithoutAssetIdentifiers() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let preview = try XCTUnwrap(context.makeImage())
        func shot(_ id: String, kind: Shot.Kind = .photo, score: Float? = nil,
                  hasPreview: Bool = true, favorite: Bool = false) -> Shot {
            .init(id: "private-id-" + id, date: nil, kind: kind, favorite: favorite,
                  burst: nil, width: 4, height: 4, preview: hasPreview ? preview : nil,
                  duration: kind == .video ? 12 : nil,
                  signal: score.map { ImageSignal(score: $0, isUtility: false) })
        }
        let groups = [
            ShotGroup(shots: [shot("alternate", score: 0.1), shot("keeper", score: 0.8)], isComparison: true),
            ShotGroup(shots: [shot("burst-favorite", favorite: true), shot("missing-burst", hasPreview: false)], isComparison: true)
        ] + [
            shot("screenshot", kind: .screenshot), shot("soft", score: -0.5),
            shot("video", kind: .video), shot("live", kind: .live),
            shot("missing", hasPreview: false)
        ].map { ShotGroup(shots: [$0], isComparison: false) }
        let ids = groups.flatMap(\.shots).map(\.id) + ["private-id-vanished"]
        let report = ReviewDryRun.render(.init(page: .init(ids: ids, next: nil), groups: groups), limitedAccess: true)

        XCTAssertEqual(report.summary.selected, 10)
        XCTAssertEqual(report.summary.reviewed, 9)
        XCTAssertEqual(report.summary.missingPreviews, 2)
        XCTAssertEqual(report.summary.comparisonGroups, 2)
        XCTAssertEqual(report.summary.keeperHints, 1, "Don't choose a winner when a group is missing a preview.")
        XCTAssertEqual(report.summary.referenceCandidates, 1)
        XCTAssertEqual(report.summary.qualityChecks, 1)
        XCTAssertEqual(report.summary.videos, 1)
        XCTAssertEqual(report.summary.livePhotos, 1)
        XCTAssertEqual(report.html.components(separatedBy: "<article>").count - 1, 9)
        XCTAssertEqual(report.html.components(separatedBy: "data:image/jpeg;base64,").count - 1, 7)
        XCTAssertEqual(report.html.components(separatedBy: "Play in Photos before deciding").count - 1, 2)
        XCTAssertTrue(report.html.contains("#2 · Photo") && report.html.contains("Suggested keeper · higher Vision score"))
        XCTAssertTrue(report.html.contains("Limited Photos access"))
        XCTAssertFalse(report.html.contains("private-id-"))
        XCTAssertFalse(report.html.contains("<script"))
    }
}
