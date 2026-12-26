import CoreGraphics
import Synchronization
@testable import PhotoReviewKit
import XCTest

@MainActor final class ComparisonPreviewsTests: XCTestCase {
    func testBoundedUniqueWindowAndAdjacentChallengers() {
        let shots = (0...10).map {
            Shot(id: String($0), date: nil, kind: .photo, favorite: false, burst: nil, width: 1, height: 1, preview: nil)
        }
        let singles = ReviewComparison(singles: shots, selected: shots[5])
        XCTAssertEqual(singles.window(index: 5, left: "5", right: nil) { $0 == "6" }.ids, ["5", "7", "6", "4"])
        let pair = ReviewComparison(shots: shots, selectedID: "0")
        XCTAssertEqual(pair.window(index: 0, left: "0", right: "1") { _ in false }.ids, ["0", "1", "2", "10"])
        XCTAssertEqual(PreviewWindow(visible: ["0"], neighbors: shots.map(\.id)).ids.count, 7)
    }

    func testWarmStepReusesPixelsAndCloseCancelsPendingWork() async throws {
        let previews = ComparisonPreviews()
        let calls = Mutex<[String]>([])
        let started = Mutex(false)
        let cancelled = Mutex(false)
        let load: @Sendable (String, Bool) async -> CGImage? = { id, network in
            XCTAssertFalse(network)
            calls.withLock { $0.append(id) }
            if id == "slow" {
                started.withLock { $0 = true }
                do { try await Task.sleep(for: .seconds(30)) } catch { cancelled.withLock { $0 = true } }
            }
            return CGContext(data: nil, width: 12, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        previews.show(PreviewWindow(visible: ["a"], neighbors: ["b"]), allowDownload: false, load: load)
        for _ in 0..<200 where previews.finished.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        let image = try XCTUnwrap(previews.images["b"])
        previews.show(PreviewWindow(visible: ["b"], neighbors: ["slow"]), allowDownload: false, load: load)
        XCTAssertTrue(previews.images["b"] === image)
        XCTAssertNil(previews.images["a"])
        for _ in 0..<200 where !started.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        previews.stop()
        for _ in 0..<200 where !cancelled.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(calls.withLock { $0.sorted() }, ["a", "b", "slow"])
        XCTAssertTrue(cancelled.withLock { $0 })
        XCTAssertTrue(previews.images.isEmpty)
    }
}
