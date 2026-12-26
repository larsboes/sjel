import AVFoundation
import CryptoKit
import Vision

private struct HashBand: Hashable {
    let video: Bool
    let index: Int
    let bits: UInt64
}

/// At most N bit differences leave at least one of N+1 disjoint bands unchanged.
/// Compare only those anchors, in input order. Never chain through a non-anchor.
func fingerprintClusters<Element>(_ items: [Element], fingerprint: (Element) -> MediaFingerprint?,
                                  accepts: (FolderReview.Evidence) -> Bool) -> [[Element]] {
    var clusters: [[Element]] = []
    var anchors: [HashBand: [Int]] = [:]
    for item in items {
        if Task.isCancelled { break }
        guard let current = fingerprint(item), let hash = current.frames.first?.hash else {
            clusters.append([item])
            continue
        }
        let video = current.duration != nil
        let bands = 1 + (video ? MediaFingerprint.videoBits : MediaFingerprint.stillBits)
        var keys: [HashBand] = []
        var candidates = Set<Int>()
        for i in 0..<bands {
            let start = i * 64 / bands, end = (i + 1) * 64 / bands
            let bits = (hash >> start) & ((1 << (end - start)) - 1)
            let key = HashBand(video: video, index: i, bits: bits)
            keys.append(key)
            if let bucket = anchors[key] { candidates.formUnion(bucket) }
        }
        if let match = candidates.sorted().first(where: { index in
            guard let evidence = fingerprint(clusters[index][0])?.evidence(comparedTo: current) else { return false }
            return accepts(evidence)
        }) {
            clusters[match].append(item)
        } else {
            for key in keys { anchors[key, default: []].append(clusters.count) }
            clusters.append([item])
        }
    }
    return clusters
}

/// Shared visual evidence. Byte identity is separate and only available for files.
public struct MediaFingerprint: Codable, Equatable, Sendable {
    struct Frame: Codable, Equatable, Sendable {
        let feature: FeaturePrintObservation
        let hash: UInt64
        let luma: Data
    }

    static let stillPixels = 512
    static let fractions = [0.0, 0.2, 0.4, 0.6, 0.8]
    static let stillBits = 4
    static let videoBits = 8
    let width: Int
    let height: Int
    let duration: Double?
    let previewHash: String?
    let frames: [Frame]

    static func still(_ image: CGImage, feature: FeaturePrintObservation?) -> Self? {
        guard let feature, let hash = perceptualHash(of: image) else { return nil }
        return Self(width: image.width, height: image.height, duration: nil, previewHash: previewPixelHash(of: image),
                    frames: [Frame(feature: feature, hash: hash, luma: Data())])
    }

    static func sample(_ generator: AVAssetImageGenerator, duration: Double) async throws
        -> (images: [FolderReview.Frame], fingerprint: Self?) {
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
        var images: [FolderReview.Frame] = [], frames: [Frame] = []
        for fraction in fractions {
            try Task.checkCancellation()
            let time = CMTime(seconds: duration * fraction, preferredTimescale: 600)
            guard let result = try? await generator.image(at: time) else { continue }
            let image = result.image
            images.append(.init(image: image, seconds: result.actualTime.seconds))
            guard let hash = perceptualHash(of: image), let luma = luminance(image),
                  let feature = await VisionRequests.perform({ try await GenerateImageFeaturePrintRequest().perform(on: image) })
            else { continue }
            frames.append(Frame(feature: feature, hash: hash, luma: luma))
        }
        guard frames.count == fractions.count, let first = images.first?.image else { return (images, nil) }
        return (images, Self(width: first.width, height: first.height, duration: duration, previewHash: nil, frames: frames))
    }

    static func acceptsDistance(_ distance: Float?) -> Bool {
        guard let distance else { return false }
        return distance <= 0.32
    }

    func evidence(comparedTo other: Self) -> FolderReview.Evidence? {
        guard min(width, height, other.width, other.height) > 0 else { return nil }
        let aspectDelta = abs(Double(width) / Double(height) - Double(other.width) / Double(other.height))
        switch (duration, other.duration) {
        case (nil, nil):
            guard aspectDelta <= 0.08, frames.count == 1, other.frames.count == 1,
                  (frames[0].hash ^ other.frames[0].hash).nonzeroBitCount <= Self.stillBits,
                  Self.acceptsDistance(featureDistance(frames[0].feature, other.frames[0].feature)) else { return nil }
            if width == other.width, height == other.height, let previewHash, previewHash == other.previewHash {
                return .samePreview
            }
            return .similarPhoto
        case let (a?, b?):
            guard a.isFinite, b.isFinite, min(a, b) > 0, abs(a - b) <= max(0.3, max(a, b) * 0.04),
                  aspectDelta <= 0.04, Self.videoAgreement(frames, other.frames) else { return nil }
            return .similarVideo
        default:
            return nil
        }
    }

    static func videoAgreement(_ a: [Frame], _ b: [Frame]) -> Bool {
        guard a.count == fractions.count, b.count == fractions.count else { return false }
        return zip(a, b).allSatisfy { first, second in
            guard (first.hash ^ second.hash).nonzeroBitCount <= videoBits,
                  acceptsDistance(featureDistance(first.feature, second.feature)),
                  !first.luma.isEmpty, first.luma.count == second.luma.count else { return false }
            let sum = zip(first.luma, second.luma).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            return Double(sum) / Double(first.luma.count) <= 8
        }
    }

    private static func luminance(_ image: CGImage) -> Data? {
        let width = 48, height = 36
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let bytes = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Data(bytes: bytes, count: width * height)
    }

    static func previewPixelHash(of image: CGImage) -> String? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let bytes = context.data else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let data = Data(bytes: bytes, count: context.bytesPerRow * height)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Computes a 64-bit horizontal gradient difference hash (dHash) over a 9x8 grayscale downsample.
    static func perceptualHash(of image: CGImage) -> UInt64? {
        let width = 9, height = 8
        let space = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: space,
            bitmapInfo: 0
        ), let bytes = context.data else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt8.self), count: width * height)
        var hash: UInt64 = 0
        var bit = 0
        for row in 0..<height {
            let rowOffset = row * width
            for col in 0..<8 {
                if pixels[rowOffset + col] > pixels[rowOffset + col + 1] {
                    hash |= (UInt64(1) << UInt64(bit))
                }
                bit += 1
            }
        }
        return hash
    }
}
