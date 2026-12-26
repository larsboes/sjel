import AVFoundation
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import Vision

public enum IndexedMediaKind: String, Codable, Equatable, Hashable, Sendable {
    case photo
    case video
}

public struct GeoCoordinate: Codable, Equatable, Hashable, Sendable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// Great-circle distance in meters using the Haversine formula.
    public func distanceMeters(to other: GeoCoordinate) -> Double {
        let earthRadiusMeters = 6_371_000.0
        let lat1 = latitude * .pi / 180.0
        let lat2 = other.latitude * .pi / 180.0
        let dLat = (other.latitude - latitude) * .pi / 180.0
        let dLon = (other.longitude - longitude) * .pi / 180.0
        let sinHalfLat = sin(dLat / 2.0)
        let sinHalfLon = sin(dLon / 2.0)
        let a = sinHalfLat * sinHalfLat + cos(lat1) * cos(lat2) * sinHalfLon * sinHalfLon
        let c = 2.0 * atan2(sqrt(min(1.0, max(0.0, a))), sqrt(max(0.0, 1.0 - a)))
        return earthRadiusMeters * c
    }

    /// Parses QuickTime ISO 6709 location strings such as `"+53.5511+009.9937+010.00/"`.
    public static func parseISO6709(_ raw: String) -> GeoCoordinate? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.firstMatch(of: /^([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)/),
              let lat = Double(match.1),
              let lon = Double(match.2),
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lon) else {
            return nil
        }
        return GeoCoordinate(latitude: lat, longitude: lon)
    }
}

public struct IndexedMediaEntry: Codable, Equatable, Identifiable, Sendable {
    public let path: String
    public let relativePath: String
    public let fileSize: Int64
    public let modifiedSeconds: Int
    public let modifiedNanoseconds: Int
    public let sha256: String
    public let kind: IndexedMediaKind
    public let duration: Double?
    public let captureDate: Date?
    public let captureTimeZoneMissing: Bool
    public let liveContentID: UUID?
    public let location: GeoCoordinate?
    public let fingerprint: MediaFingerprint?
    public let audioKey: String?
    public let pixelWidth: Int?
    public let pixelHeight: Int?

    public var id: String { path }
    public var url: URL { URL(filePath: path) }
    public var filename: String { url.lastPathComponent }
    public var parentDirectory: String { url.deletingLastPathComponent().path }
    public var effectiveDate: Date { captureDate ?? Date(timeIntervalSince1970: TimeInterval(modifiedSeconds)) }

    public init(
        path: String,
        relativePath: String,
        fileSize: Int64,
        modifiedSeconds: Int,
        modifiedNanoseconds: Int = 0,
        sha256: String,
        kind: IndexedMediaKind,
        duration: Double? = nil,
        captureDate: Date? = nil,
        captureTimeZoneMissing: Bool = false,
        liveContentID: UUID? = nil,
        location: GeoCoordinate? = nil,
        fingerprint: MediaFingerprint? = nil,
        audioKey: String? = nil,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil
    ) {
        self.path = path
        self.relativePath = relativePath
        self.fileSize = fileSize
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
        self.sha256 = sha256
        self.kind = kind
        self.duration = duration
        self.captureDate = captureDate
        self.captureTimeZoneMissing = captureTimeZoneMissing
        self.liveContentID = liveContentID
        self.location = location
        self.fingerprint = fingerprint
        self.audioKey = audioKey
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    func matches(stamp: FolderReview.FileStamp, relativePath: String) -> Bool {
        fileSize == stamp.bytes &&
        modifiedSeconds == stamp.modified &&
        modifiedNanoseconds == stamp.nanoseconds &&
        self.relativePath == relativePath
    }
}

public struct CrossFolderMatchGroup: Identifiable, Equatable, Sendable {
    public enum MatchKind: String, Codable, Equatable, Sendable {
        case exactDuplicate = "Exact duplicate bytes"
        case samePreview = "Same rendered image"
        case similarVisual = "Visually similar stills"
        case similarVideo = "Similar videos"
    }

    public let id: String
    public let kind: MatchKind
    public let entries: [IndexedMediaEntry]
    public let spansMultipleFolders: Bool

    public init(id: String, kind: MatchKind, entries: [IndexedMediaEntry]) {
        self.id = id
        self.kind = kind
        self.entries = entries
        self.spansMultipleFolders = Set(entries.map(\.parentDirectory)).count > 1
    }
}

public struct FolderMediaIndexSummary: Equatable, Sendable {
    public let totalFiles: Int
    public let reusedFromCache: Int
    public let newlyIndexed: Int
    public let prunedMissing: Int
    public let unreadablePaths: [String]
}

public struct FolderMediaIndexResult: Equatable, Sendable {
    public let index: FolderMediaIndex
    public let summary: FolderMediaIndexSummary
}

/// Persistent cross-folder media index stored as JSON in Application Support.
public struct FolderMediaIndex: Codable, Equatable, Sendable {
    public static let currentVersion = 3

    enum VersionError: LocalizedError {
        case newerIndex
        var errorDescription: String? { "This index requires a newer version of Photo Review." }
    }

    static func canReuse(version: Int) throws -> Bool {
        guard version <= currentVersion else { throw VersionError.newerIndex }
        return version == currentVersion
    }

    public var version: Int
    public var rootPaths: [String]
    public var updatedAt: Date
    public var entries: [String: IndexedMediaEntry]

    public init(
        version: Int = currentVersion,
        rootPaths: [String] = [],
        updatedAt: Date = .now,
        entries: [String: IndexedMediaEntry] = [:]
    ) {
        self.version = version
        self.rootPaths = rootPaths
        self.updatedAt = updatedAt
        self.entries = entries
    }

    public var sortedEntries: [IndexedMediaEntry] {
        entries.values.sorted { $0.path < $1.path }
    }

    public static func defaultURL(
        for root: URL? = nil,
        stateDirectory: URL = PhotoReviewStorage.stateDirectory()
    ) -> URL {
        let directory = stateDirectory.appending(path: "MediaIndex", directoryHint: .isDirectory)
        if let root {
            let key = FolderReview.key(root.standardizedFileURL.path)
            return directory.appending(path: "\(key).json")
        }
        return directory.appending(path: "media-index.json")
    }

    public static func load(from url: URL) throws -> FolderMediaIndex {
        do {
            let data = try Data(contentsOf: url)
            struct Header: Decodable { let version: Int }
            let decoder = JSONDecoder()
            let version = try decoder.decode(Header.self, from: data).version
            guard try canReuse(version: version) else { return FolderMediaIndex() }
            return try decoder.decode(FolderMediaIndex.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return FolderMediaIndex()
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return FolderMediaIndex()
        }
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }

    /// Groups exact duplicates and visual/video matches across the indexed tree.
    public func findDuplicateGroups(crossFolderOnly: Bool = false) -> [CrossFolderMatchGroup] {
        let all = sortedEntries
        var groups: [CrossFolderMatchGroup] = []

        // 1. Exact byte duplicates (same SHA-256).
        let byHash = Dictionary(grouping: all, by: \.sha256)
        for (hash, bucket) in byHash where bucket.count > 1 {
            let sorted = bucket.sorted { $0.path < $1.path }
            groups.append(CrossFolderMatchGroup(
                id: "exact:\(hash)",
                kind: .exactDuplicate,
                entries: sorted
            ))
        }

        // Keep one representative per exact-hash group so visual similarity also bridges exact copies
        // in different formats (e.g. PNG vs JPEG copy of the same image).
        var representatives: [IndexedMediaEntry] = []
        var seenHashes = Set<String>()
        for entry in all where seenHashes.insert(entry.sha256).inserted {
            representatives.append(entry)
        }

        // Use the same pair verdict as folder review. A preview match does not
        // remove that representative from comparisons with other images.
        for (evidence, kind) in [(FolderReview.Evidence.samePreview, CrossFolderMatchGroup.MatchKind.samePreview),
                                 (.similarPhoto, .similarVisual), (.similarVideo, .similarVideo)] {
            let candidates = representatives.filter { ($0.kind == .video) == (evidence == .similarVideo) }
            let clusters = fingerprintClusters(candidates, fingerprint: \.fingerprint, accepts: { $0 == evidence })
            for cluster in clusters where cluster.count > 1 {
                let expanded = expandRepresentatives(cluster, from: byHash)
                groups.append(CrossFolderMatchGroup(id: "\(kind.rawValue):\(expanded[0].sha256)",
                                                    kind: kind, entries: expanded))
            }
        }

        let filtered = crossFolderOnly ? groups.filter(\.spansMultipleFolders) : groups
        return filtered.sorted { lhs, rhs in
            let lRank = matchRank(lhs.kind), rRank = matchRank(rhs.kind)
            if lRank != rRank { return lRank < rRank }
            if lhs.entries.count != rhs.entries.count { return lhs.entries.count > rhs.entries.count }
            return lhs.id < rhs.id
        }
    }

    private func expandRepresentatives(
        _ representatives: [IndexedMediaEntry],
        from byHash: [String: [IndexedMediaEntry]]
    ) -> [IndexedMediaEntry] {
        var seen = Set<String>()
        var expanded: [IndexedMediaEntry] = []
        for rep in representatives {
            for candidate in byHash[rep.sha256] ?? [rep] where seen.insert(candidate.path).inserted {
                expanded.append(candidate)
            }
        }
        return expanded.sorted { $0.path < $1.path }
    }

    private func matchRank(_ kind: CrossFolderMatchGroup.MatchKind) -> Int {
        switch kind {
        case .exactDuplicate: 0
        case .samePreview: 1
        case .similarVisual: 2
        case .similarVideo: 3
        }
    }

}

/// Recursively traverses local media folders and incrementally updates a persistent `FolderMediaIndex`.
public enum FolderMediaIndexer {

    public static func index(
        root: URL,
        storeURL: URL? = nil,
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> FolderMediaIndexResult {
        let persistenceURL = storeURL ?? FolderMediaIndex.defaultURL(for: root)
        let existing = try FolderMediaIndex.load(from: persistenceURL)
        return try await index(roots: [root], existing: existing, storeURL: persistenceURL, progress: progress)
    }

    public static func index(
        roots: [URL],
        existing: FolderMediaIndex = FolderMediaIndex(),
        progress: (@Sendable (Int, Int) -> Void)? = nil
    ) async throws -> FolderMediaIndexResult {
        try await index(roots: roots, existing: existing, storeURL: nil, progress: progress)
    }

    private static func index(
        roots: [URL], existing: FolderMediaIndex, storeURL: URL?,
        progress: (@Sendable (Int, Int) -> Void)?
    ) async throws -> FolderMediaIndexResult {
        let existing = try FolderMediaIndex.canReuse(version: existing.version) ? existing : FolderMediaIndex()
        let validatedRoots = try roots.map { try FolderReview.validateDirectory($0) }
        var discovered: [(url: URL, relativePath: String, kind: IndexedMediaKind, stamp: FolderReview.FileStamp)] = []

        for root in validatedRoots {
            try collectMediaFiles(under: root, current: root, into: &discovered)
        }
        discovered.sort { $0.url.path < $1.url.path }

        let total = discovered.count
        progress?(0, total)

        let rootPrefixes = validatedRoots.map { root in
            let p = root.path
            return p.hasSuffix("/") ? p : p + "/"
        }

        // Preserve entries outside the currently scanned roots (for multi-root indices),
        // and prune missing files under the roots being scanned now.
        var nextEntries: [String: IndexedMediaEntry] = [:]
        var prunedMissing = 0
        let discoveredPaths = Set(discovered.map { $0.url.path })
        for (path, entry) in existing.entries {
            let underScannedRoot = rootPrefixes.contains { path.hasPrefix($0) }
            if underScannedRoot {
                if !discoveredPaths.contains(path) {
                    prunedMissing += 1
                }
            } else {
                nextEntries[path] = entry
            }
        }

        var reusedFromCache = 0
        var newlyIndexed = 0
        var unreadablePaths: [String] = []

        // A checkpoint must retain valid hits beyond the current scan position.
        for candidate in discovered {
            let path = candidate.url.path
            if let cached = existing.entries[path],
               cached.matches(stamp: candidate.stamp, relativePath: candidate.relativePath) {
                nextEntries[path] = cached
            }
        }
        let mergedRoots = Array(Set(existing.rootPaths + validatedRoots.map(\.path))).sorted()
        func snapshot() -> FolderMediaIndex {
            FolderMediaIndex(rootPaths: mergedRoots, entries: nextEntries)
        }

        // Grow the interval as the snapshot grows. Cancellation always flushes the tail.
        var nextSave = 8
        var saved = 0
        do {
            for (offset, candidate) in discovered.enumerated() {
                try Task.checkCancellation()
                let path = candidate.url.path
                if nextEntries[path] != nil {
                    reusedFromCache += 1
                } else if let entry = try await buildEntry(
                    url: candidate.url,
                    relativePath: candidate.relativePath,
                    kind: candidate.kind,
                    stamp: candidate.stamp
                ) {
                    nextEntries[path] = entry
                    newlyIndexed += 1
                    if let storeURL, newlyIndexed == nextSave {
                        try snapshot().save(to: storeURL)
                        saved = newlyIndexed
                        nextSave += max(16, nextEntries.count / 4)
                    }
                } else {
                    unreadablePaths.append(path)
                }
                if (offset + 1).isMultiple(of: 8) || offset + 1 == total {
                    progress?(offset + 1, total)
                }
            }
            try Task.checkCancellation()
        } catch {
            if let storeURL, newlyIndexed > saved { try snapshot().save(to: storeURL) }
            throw error
        }

        let updatedIndex = snapshot()
        if let storeURL { try updatedIndex.save(to: storeURL) }
        let summary = FolderMediaIndexSummary(
            totalFiles: discovered.count,
            reusedFromCache: reusedFromCache,
            newlyIndexed: newlyIndexed,
            prunedMissing: prunedMissing,
            unreadablePaths: unreadablePaths
        )
        return FolderMediaIndexResult(index: updatedIndex, summary: summary)
    }

    private static func collectMediaFiles(
        under root: URL,
        current: URL,
        into output: inout [(url: URL, relativePath: String, kind: IndexedMediaKind, stamp: FolderReview.FileStamp)]
    ) throws {
        try Task.checkCancellation()
        let children = try FileManager.default.contentsOfDirectory(
            at: current,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        )
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"

        for child in children {
            let name = child.lastPathComponent
            guard FolderReview.isSafePathComponent(name) else { continue }
            var info = stat()
            guard lstat(child.path, &info) == 0 else { continue }
            let fileType = info.st_mode & S_IFMT

            if fileType == S_IFDIR {
                try collectMediaFiles(under: root, current: child, into: &output)
            } else if fileType == S_IFREG {
                guard let utType = FolderReview.mediaType(child.pathExtension) else { continue }
                guard !FolderReview.blocked.contains(FolderReview.familyName(child)),
                      let stamp = FolderReview.fileStamp(child) else { continue }
                let kind: IndexedMediaKind = utType.conforms(to: .movie) ? .video : .photo
                let fullPath = child.standardizedFileURL.path
                let relPath = fullPath.hasPrefix(rootPath) ? String(fullPath.dropFirst(rootPath.count)) : name
                output.append((child.standardizedFileURL, relPath, kind, stamp))
            }
        }
    }

    private static func buildEntry(
        url: URL,
        relativePath: String,
        kind: IndexedMediaKind,
        stamp: FolderReview.FileStamp
    ) async throws -> IndexedMediaEntry? {
        guard let digest = try FolderReview.sha256Digest(of: url, expectedStamp: stamp) else {
            return nil
        }
        let sha256Hex = digest.map { String(format: "%02x", $0) }.joined()

        switch kind {
        case .photo:
            guard let info = decodeStillMetadata(at: url) else { return nil }
            let feature = try? await GenerateImageFeaturePrintRequest().perform(on: info.image)
            return IndexedMediaEntry(
                path: url.path,
                relativePath: relativePath,
                fileSize: stamp.bytes,
                modifiedSeconds: stamp.modified,
                modifiedNanoseconds: stamp.nanoseconds,
                sha256: sha256Hex,
                kind: .photo,
                captureDate: info.captureDate,
                captureTimeZoneMissing: info.captureTimeZoneMissing,
                liveContentID: info.liveContentID,
                location: info.location,
                fingerprint: .still(info.image, feature: feature),
                audioKey: nil,
                pixelWidth: info.pixelWidth,
                pixelHeight: info.pixelHeight
            )

        case .video:
            guard let info = try await decodeVideoMetadata(at: url) else { return nil }
            return IndexedMediaEntry(
                path: url.path,
                relativePath: relativePath,
                fileSize: stamp.bytes,
                modifiedSeconds: stamp.modified,
                modifiedNanoseconds: stamp.nanoseconds,
                sha256: sha256Hex,
                kind: .video,
                duration: info.duration,
                captureDate: info.captureDate,
                liveContentID: info.liveContentID,
                location: info.location,
                fingerprint: info.fingerprint,
                audioKey: info.audioKey,
                pixelWidth: info.pixelWidth,
                pixelHeight: info.pixelHeight
            )
        }
    }

    private struct StillMetadata {
        let captureDate: Date?
        let captureTimeZoneMissing: Bool
        let liveContentID: UUID?
        let location: GeoCoordinate?
        let image: CGImage
        let pixelWidth: Int?
        let pixelHeight: Int?
    }

    private static func decodeStillMetadata(at url: URL) -> StillMetadata? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: MediaFingerprint.stillPixels
                  ] as CFDictionary) else { return nil }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
            let tiff = props?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            let gps = props?[kCGImagePropertyGPSDictionary] as? [CFString: Any]

            let rawDate = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
                ?? (exif?[kCGImagePropertyExifDateTimeDigitized] as? String)
                ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String)
            let offset = exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String
            let captureDate = rawDate.flatMap { parseEXIFDate($0, offset: offset) }
            let location = parseGPSDictionary(gps)

            let pixelWidth = (props?[kCGImagePropertyPixelWidth] as? Int) ?? thumbnail.width
            let pixelHeight = (props?[kCGImagePropertyPixelHeight] as? Int) ?? thumbnail.height
            return StillMetadata(
                captureDate: captureDate,
                captureTimeZoneMissing: captureDate != nil && (offset ?? "").isEmpty,
                liveContentID: LiveContentID.still(props),
                location: location,
                image: thumbnail,
                pixelWidth: pixelWidth,
                pixelHeight: pixelHeight
            )
        }
    }

    private struct VideoMetadata {
        let duration: Double
        let liveContentID: UUID?
        let captureDate: Date?
        let location: GeoCoordinate?
        let fingerprint: MediaFingerprint?
        let audioKey: String
        let pixelWidth: Int?
        let pixelHeight: Int?
    }

    private static func decodeVideoMetadata(at url: URL) async throws -> VideoMetadata? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds,
              duration.isFinite, duration > 0 else { return nil }

        let commonMetadata = (try? await asset.load(.commonMetadata)) ?? []
        let qtMetadata = (try? await asset.loadMetadata(for: .quickTimeMetadata)) ?? []

        var captureDate: Date?
        if let dateItem = AVMetadataItem.metadataItems(from: commonMetadata, filteredByIdentifier: .commonIdentifierCreationDate).first
            ?? AVMetadataItem.metadataItems(from: qtMetadata, filteredByIdentifier: .quickTimeMetadataCreationDate).first {
            if let dateVal = try? await dateItem.load(.dateValue) {
                captureDate = dateVal
            } else if let strVal = try? await dateItem.load(.stringValue) {
                captureDate = parseISO8601Date(strVal)
            }
        }

        var location: GeoCoordinate?
        if let locItem = AVMetadataItem.metadataItems(from: commonMetadata, filteredByIdentifier: .commonIdentifierLocation).first
            ?? AVMetadataItem.metadataItems(from: qtMetadata, filteredByIdentifier: .quickTimeMetadataLocationISO6709).first,
           let locStr = try? await locItem.load(.stringValue) {
            location = GeoCoordinate.parseISO6709(locStr)
        }

        var pixelWidth: Int?
        var pixelHeight: Int?
        if let videoTrack = (try? await asset.loadTracks(withMediaType: .video))?.first,
           let naturalSize = try? await videoTrack.load(.naturalSize),
           let transform = try? await videoTrack.load(.preferredTransform) {
            let transformed = naturalSize.applying(transform)
            pixelWidth = Int(abs(transformed.width).rounded())
            pixelHeight = Int(abs(transformed.height).rounded())
        }

        let fingerprint = try await MediaFingerprint.sample(AVAssetImageGenerator(asset: asset), duration: duration).fingerprint
        let audioKey = await FolderReview.audioSample(url).cacheKey

        return VideoMetadata(
            duration: duration,
            liveContentID: await LiveContentID.movie(qtMetadata),
            captureDate: captureDate,
            location: location,
            fingerprint: fingerprint,
            audioKey: audioKey,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight
        )
    }

    static func parseEXIFDate(_ raw: String, offset: String? = nil) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if let offset, !offset.isEmpty {
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ssXXXXX"
            if let dated = formatter.date(from: "\(raw)\(offset)") {
                return dated
            }
        }
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: raw)
    }

    private static func parseISO8601Date(_ raw: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFrac.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }

    private static func parseGPSDictionary(_ gps: [CFString: Any]?) -> GeoCoordinate? {
        guard let gps,
              let rawLat = (gps[kCGImagePropertyGPSLatitude] as? NSNumber)?.doubleValue,
              let rawLon = (gps[kCGImagePropertyGPSLongitude] as? NSNumber)?.doubleValue else {
            return nil
        }
        let latRef = (gps[kCGImagePropertyGPSLatitudeRef] as? String)?.uppercased() ?? "N"
        let lonRef = (gps[kCGImagePropertyGPSLongitudeRef] as? String)?.uppercased() ?? "E"
        let lat = latRef == "S" ? -abs(rawLat) : abs(rawLat)
        let lon = lonRef == "W" ? -abs(rawLon) : abs(rawLon)
        guard (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon) else { return nil }
        return GeoCoordinate(latitude: lat, longitude: lon)
    }
}
