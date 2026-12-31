import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The two copies of a picture for the board. A new drawing has no position, camera or time in it. The original stays where it is.
public struct SharedPicture: Sendable, Equatable {
    /// `LONGEST_SIDE` in `web/src/lib/life/sizes.ts` owns these limits. The web app refuses a larger copy.
    static let largeSide = 1600, smallSide = 480
    public let large, small: Data
    /// Height for each width.
    public let ratio: Double

    init(large: Data, small: Data, ratio: Double) { (self.large, self.small, self.ratio) = (large, small, ratio) }

    /// Nil when the file is no picture. It never opens a photo in its full size, because a share sheet gets little memory.
    public init?(_ file: URL) {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let large = Self.drawing(source, Self.largeSide), let small = Self.drawing(source, Self.smallSide),
              let largeFile = Self.jpeg(large), let smallFile = Self.jpeg(small) else { return nil }
        self.init(large: largeFile, small: smallFile, ratio: Double(large.height) / Double(large.width))
    }

    private static func drawing(_ source: CGImageSource, _ side: Int) -> CGImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let paper = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // A JPEG has no clear parts. They would turn black.
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        paper.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        paper.fill(whole)
        paper.draw(image, in: whole)
        return paper.makeImage()
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(file) ? data as Data : nil
    }
}
