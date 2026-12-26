import ImageIO
import UniformTypeIdentifiers
@testable import PhotoReviewKit
import XCTest

final class ComparisonMetadataTests: XCTestCase {
    func testReadEXIFFromSyntheticFileAndCompareRawValues() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "still.jpg")
        let image = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let exif: [CFString: Any] = [kCGImagePropertyExifLensModel: "Fixture", kCGImagePropertyExifExposureTime: 0.008,
                                     kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifISOSpeedRatings: [160]]
        CGImageDestinationAddImage(output, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let facts = ComparisonMetadata(bytes: try Int64(Data(contentsOf: url).count), source: source)
        XCTAssertEqual(facts.lens, "Fixture")
        XCTAssertEqual(facts.aperture, 2.8)
        XCTAssertEqual(facts.iso, 160)
        XCTAssertTrue(facts.value(.exposure)?.contains("125") == true)
        XCTAssertEqual(facts.value(.pixels), "64×48")
        var copy = facts
        copy.bytes = facts.bytes.map { $0 + 1 }
        XCTAssertEqual(ComparisonMetadata.Field.allCases.filter { facts.differs($0, from: copy) }, [.file])
        let unknown = ComparisonMetadata(width: 0, height: 0, bytes: 0)
        for field in ComparisonMetadata.Field.allCases {
            XCTAssertNil(unknown.value(field))
            XCTAssertTrue(unknown.differs(field, from: facts))
            XCTAssertTrue(facts.differs(field, from: unknown))
            XCTAssertFalse(unknown.differs(field, from: unknown))
            XCTAssertFalse(facts.differs(field, from: nil))
        }
    }
}
