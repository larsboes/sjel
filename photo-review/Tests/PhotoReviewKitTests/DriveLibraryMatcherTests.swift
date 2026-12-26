import Foundation
import XCTest
@testable import PhotoReviewKit

final class DriveLibraryMatcherTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_600_000_000.25)

    func testStillRulesKeepAmbiguousMatchesAndRequireBothFields() {
        let library: [LibraryMedia] = [
            .init(id: "name", kind: .photo, originalFilename: "IMG.JPG", fileSize: 400),
            .init(id: "wrong-size", kind: .photo, originalFilename: "IMG.JPG", fileSize: 399),
            .init(id: "wrong-name", kind: .photo, originalFilename: "other.JPG", fileSize: 400),
            .init(id: "pixels", kind: .photo, captureDate: date.addingTimeInterval(0.7), pixelWidth: 200, pixelHeight: 100),
            .init(id: "wrong-pixels", kind: .photo, captureDate: date, pixelWidth: 100, pixelHeight: 200),
            .init(id: "next-second", kind: .photo, captureDate: date.addingTimeInterval(0.8), pixelWidth: 200, pixelHeight: 100),
            .init(id: "video", kind: .video, captureDate: date, pixelWidth: 200, pixelHeight: 100)
        ]
        let entry = IndexedMediaEntry(path: "/IMG.JPG", relativePath: "IMG.JPG", fileSize: 400,
                                      modifiedSeconds: 0, sha256: "x", kind: .photo, captureDate: date,
                                      pixelWidth: 200, pixelHeight: 100)
        let result = DriveLibraryMatcher(library: library).match(entry)
        XCTAssertEqual(result.candidates.map(\.assetID), ["name", "pixels"])
        XCTAssertEqual(result.candidates.map(\.rule), [.originalNameAndSize, .captureSecondAndPixels])
        XCTAssertEqual(result.uploaded, .unknown)
    }

    func testOnlyZonelessCameraDatesAllowWholeHourCorrections() {
        let offsets: [Double] = [-10_800, -7_201, -3_600, -2, 1, 3_602, 5_400, 7_201, 7_201.01]
        let matcher = DriveLibraryMatcher(library: offsets.enumerated().map { index, delta in
            LibraryMedia(id: String(index), kind: .photo, captureDate: date.addingTimeInterval(delta),
                         pixelWidth: 100, pixelHeight: 100)
        })
        func entry(zoneless: Bool, captured: Date?) -> IndexedMediaEntry {
            IndexedMediaEntry(path: "/still.jpg", relativePath: "still.jpg", fileSize: 500,
                              modifiedSeconds: Int(date.timeIntervalSince1970), sha256: "a", kind: .photo,
                              captureDate: captured, captureTimeZoneMissing: zoneless,
                              pixelWidth: 100, pixelHeight: 100)
        }
        let result = matcher.match(entry(zoneless: true, captured: date))
        XCTAssertEqual(result.candidates.map(\.assetID), ["1", "2", "4", "7"])
        XCTAssertTrue(result.candidates.allSatisfy { $0.rule == .cameraClockAndPixels })
        XCTAssertTrue(matcher.match(entry(zoneless: false, captured: date)).candidates.isEmpty)
        XCTAssertTrue(matcher.match(entry(zoneless: true, captured: nil)).candidates.isEmpty)
    }

    func testVideoRequiresLiveIDOrVideoTimeAndDuration() {
        let id = UUID()
        let matcher = DriveLibraryMatcher(library: [
            .init(id: "live", kind: .photo, liveContentID: id),
            .init(id: "still", kind: .photo, captureDate: date, duration: 10),
            .init(id: "early", kind: .video, captureDate: date.addingTimeInterval(-2), duration: 9),
            .init(id: "late", kind: .video, captureDate: date.addingTimeInterval(2), duration: 11),
            .init(id: "too-late", kind: .video, captureDate: date.addingTimeInterval(2.01), duration: 10),
            .init(id: "too-long", kind: .video, captureDate: date, duration: 11.01),
            .init(id: "unknown", kind: .video, captureDate: date)
        ])
        let entry = IndexedMediaEntry(path: "/clip.mov", relativePath: "clip.mov", fileSize: 300, modifiedSeconds: 0,
                                      sha256: "h", kind: .video, duration: 10, captureDate: date, liveContentID: id)
        let result = matcher.match(entry)
        XCTAssertEqual(result.candidates.map(\.assetID), ["early", "late", "live"])
        XCTAssertEqual(result.candidates.map(\.rule), [.captureTimeAndDuration, .captureTimeAndDuration, .liveContentID])
        XCTAssertEqual(result.uploaded, .unknown)
    }
}
