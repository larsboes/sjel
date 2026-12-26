import AVFoundation
import ImageIO
import Photos

enum LiveContentID {
    static func still(_ properties: [CFString: Any]?) -> UUID? {
        guard let maker = properties?[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
              let value = maker["17"] as? String else { return nil }
        return UUID(uuidString: value)
    }

    static func movie(_ metadata: [AVMetadataItem]) async -> UUID? {
        let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .quickTimeMetadataContentIdentifier).first
        guard let value = try? await item?.load(.stringValue) else { return nil }
        return UUID(uuidString: value)
    }
}

/// Plain metadata, not a PhotoKit handle. A Live Photo is a still with a content ID.
public struct LibraryMedia: Sendable {
    public let id: String
    public let kind: IndexedMediaKind
    public let originalFilename: String?
    public let fileSize: Int64?
    public let captureDate: Date?
    public let duration: Double?
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let liveContentID: UUID?

    public init(id: String, kind: IndexedMediaKind, originalFilename: String? = nil, fileSize: Int64? = nil,
                captureDate: Date? = nil, duration: Double? = nil, pixelWidth: Int? = nil, pixelHeight: Int? = nil,
                liveContentID: UUID? = nil) {
        self.id = id
        self.kind = kind
        self.originalFilename = originalFilename
        self.fileSize = fileSize
        self.captureDate = captureDate
        self.duration = duration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.liveContentID = liveContentID
    }

    init?(asset: PHAsset, readLiveID: Bool) {
        switch asset.mediaType {
        case .video:
            self.init(id: asset.localIdentifier, kind: .video, captureDate: asset.creationDate, duration: asset.duration)
        case .image:
            let original = PHAssetResource.assetResources(for: asset).first { $0.type == .photo }
            let liveID = readLiveID && asset.mediaSubtypes.contains(.photoLive) ? Self.localLiveID(asset) : nil
            self.init(id: asset.localIdentifier, kind: .photo,
                      originalFilename: asset.extendedMetadata.originalFilename ?? original?.filename,
                      fileSize: original?.dataSize.map(Int64.init), captureDate: asset.creationDate,
                      pixelWidth: original?.pixelWidth ?? asset.pixelWidth, pixelHeight: original?.pixelHeight ?? asset.pixelHeight,
                      liveContentID: liveID)
        default:
            return nil
        }
    }

    private static func localLiveID(_ asset: PHAsset) -> UUID? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.version = .original
        options.isNetworkAccessAllowed = false
        var identifier: UUID?
        PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return }
            identifier = LiveContentID.still(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        }
        return identifier
    }
}

public struct DriveLibraryMatch: Encodable, Sendable {
    public enum UploadState: String, Encodable, Sendable { case unknown }
    public enum Rule: String, Encodable, Sendable {
        case originalNameAndSize, captureSecondAndPixels, cameraClockAndPixels, liveContentID, captureTimeAndDuration
    }
    public struct Candidate: Encodable, Sendable {
        public let assetID: String
        public let rule: Rule
    }

    public let path: String
    public let candidates: [Candidate]
    public let uploaded: UploadState = .unknown
}

public struct DriveLibraryMatcher: Sendable {
    private struct Original: Hashable {
        let filename: String
        let bytes: Int64
    }

    private var originals: [Original: [String]] = [:]
    private var live: [UUID: [String]] = [:]
    private var bySecond: [Double: [LibraryMedia]] = [:]

    public init(library: [LibraryMedia]) {
        for asset in library {
            if asset.kind == .photo, let name = asset.originalFilename, let size = asset.fileSize, size > 0 {
                originals[Original(filename: name, bytes: size), default: []].append(asset.id)
            }
            if let id = asset.liveContentID { live[id, default: []].append(asset.id) }
            if let date = asset.captureDate {
                bySecond[floor(date.timeIntervalSince1970), default: []].append(asset)
            }
        }
    }

    /// The caller supplies the authorized scope. Do not fetch a library, prompt, or download originals here.
    public static func match(_ entries: [IndexedMediaEntry], assets: [PHAsset]) async throws -> [DriveLibraryMatch] {
        let readLiveID = entries.contains { $0.kind == .video && $0.liveContentID != nil }
        let library = try assets.compactMap { asset in
            try Task.checkCancellation()
            return autoreleasepool { LibraryMedia(asset: asset, readLiveID: readLiveID) }
        }
        let matcher = Self(library: library)
        return try entries.map { entry in
            try Task.checkCancellation()
            return matcher.match(entry)
        }
    }

    /// Keep all candidate IDs. Prefer direct identifiers over clock evidence for the same asset.
    public func match(_ entry: IndexedMediaEntry) -> DriveLibraryMatch {
        var hits: [String: DriveLibraryMatch.Rule] = [:]
        switch entry.kind {
        case .photo:
            if let date = entry.captureDate, let width = entry.pixelWidth, width > 0,
               let height = entry.pixelHeight, height > 0 {
                let second = floor(date.timeIntervalSince1970)
                let hours = entry.captureTimeZoneMissing ? -2...2 : 0...0
                let tolerance = entry.captureTimeZoneMissing ? 1 : 0
                for hour in hours {
                    let offset = Double(hour * 3600)
                    for delta in -tolerance...tolerance {
                        let key = second + offset + Double(delta)
                        for asset in bySecond[key] ?? [] where asset.kind == .photo {
                            guard asset.pixelWidth == width, asset.pixelHeight == height,
                                  let capture = asset.captureDate else { continue }
                            if key == second {
                                hits[asset.id] = .captureSecondAndPixels
                            } else if abs(capture.timeIntervalSince(date) - offset) <= 1 {
                                hits[asset.id] = .cameraClockAndPixels
                            }
                        }
                    }
                }
            }
            let original = Original(filename: entry.filename, bytes: entry.fileSize)
            for id in originals[original] ?? [] { hits[id] = .originalNameAndSize }
        case .video:
            if let date = entry.captureDate, let duration = entry.duration, duration > 0 {
                let second = floor(date.timeIntervalSince1970)
                for delta in -2...2 {
                    for asset in bySecond[second + Double(delta)] ?? [] where asset.kind == .video {
                        guard let capture = asset.captureDate, abs(capture.timeIntervalSince(date)) <= 2,
                              let length = asset.duration, length > 0, abs(length - duration) <= 1 else { continue }
                        hits[asset.id] = .captureTimeAndDuration
                    }
                }
            }
            if let contentID = entry.liveContentID {
                for id in live[contentID] ?? [] { hits[id] = .liveContentID }
            }
        }
        let candidates = hits.map { DriveLibraryMatch.Candidate(assetID: $0.key, rule: $0.value) }
        return DriveLibraryMatch(path: entry.path, candidates: candidates.sorted { $0.assetID < $1.assetID })
    }
}
