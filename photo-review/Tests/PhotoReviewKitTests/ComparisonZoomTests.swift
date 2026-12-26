import CoreGraphics
@testable import PhotoReviewKit
import XCTest

final class ComparisonZoomTests: XCTestCase {
    let box = CGSize(width: 501, height: 300)
    let pixels = CGSize(width: 4001, height: 2000)

    func testNativeIsOneToOneEvenForSmallerImagesAndOddWidths() {
        var zoom = ComparisonZoom()
        zoom.actualPixels()
        for scale: CGFloat in [1, 2] {
            for source in [pixels, CGSize(width: 30, height: 90)] {
                let size = zoom.size(pixels: source, in: box, displayScale: scale)
                XCTAssertEqual(size.width * scale, source.width)
                XCTAssertEqual(size.height * scale, source.height)
                let origin = zoom.origin(image: size, in: box, displayScale: scale, faceRect: nil)
                XCTAssertEqual((origin.x * scale).rounded(), origin.x * scale)
            }
        }
    }

    func testPinchAndNormalizedPanTrackAcrossPanes() {
        var zoom = ComparisonZoom().pinched(2, pixels: pixels, in: box, displayScale: 2)
        let size = zoom.size(pixels: pixels, in: box, displayScale: 2)
        XCTAssertEqual(size.width, 1002, accuracy: 0.001)
        zoom.pan = zoom.dragged(CGSize(width: 100.2, height: 0), image: size)
        let smaller = CGSize(width: 300, height: 200)
        let otherSize = zoom.size(pixels: pixels, in: smaller, displayScale: 2)
        XCTAssertEqual(zoom.origin(image: otherSize, in: smaller, displayScale: 2, faceRect: nil).x, -90)
        let fit = zoom.pinched(0.4, pixels: pixels, in: box, displayScale: 2)
        XCTAssertFalse(fit.detail)
        XCTAssertEqual(fit.pan, .zero)
    }

    func testFaceAndNativeModesResetTogether() {
        var zoom = ComparisonZoom()
        zoom.face = true
        XCTAssertTrue(zoom.detail)
        XCTAssertEqual(zoom.scale, 3)
        zoom.actualPixels()
        XCTAssertFalse(zoom.face)
        zoom.detail = false
        XCTAssertFalse(zoom.native)
        XCTAssertEqual(zoom.size(pixels: .zero, in: box, displayScale: 2), .zero)
    }
}
