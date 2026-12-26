import AVFoundation
import CryptoKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Local, read-only evidence for one folder. No PhotoKit calls or automatic dispositions.
public enum FolderReview {
    public enum Evidence: String, Sendable {
        case sameBytes = "Same file bytes"
        case samePreview = "Same preview pixels, different file bytes"
        case similarPhoto = "Similar stills"
        case similarVideo = "Similar sampled video frames"
    }

    public struct Frame: Sendable {
        public let image: CGImage
        public let seconds: Double?
    }

    public struct Item: Sendable {
        public let url: URL
        public let bytes: Int64
        public let frames: [Frame]
        public let captureTime: String?
        public let aesthetics: Float?
        public let duration: Double?
        public let companions: [String]
    }

    public struct Pair: Identifiable, Sendable {
        public var id: [URL] { [first.url, second.url] }
        public let first: Item
        public let second: Item
        public let evidence: Evidence
        public let audio: String?
        public let reviewKey: String
    }

    public struct Report: Sendable {
        public let reviewedNames: [String]
        public let unreadableNames: [String]
        public var checked: Int { reviewedNames.count }
        public var unreadable: Int { unreadableNames.count }
        public let skipped: Int
        public let batchRange: Range<Int>
        public let total: Int
        public let cursor: Cursor
        public let next: Cursor?
        public let restarted: Bool
        public let pairs: [Pair]
    }

    enum Failure: LocalizedError {
        case unsuitableFolder
        var errorDescription: String? { "Choose a local folder outside vault access gates, app libraries, and backups." }
    }

    private static let limit = 128
    private static let sidecars: Set<String> = ["aae", "xmp", "lrv", "thm"]
    static let blocked: Set<String> = ["identity", "credentials", "_credentials", "_private", "backup", "backups", "time machine", "_quarantine"]
    private static let blockedExtensions: Set<String> = ["app", "photoslibrary", "photolibrary", "bundle"]

    static func validateDirectory(_ directory: URL) throws -> URL {
        let folder = directory.standardizedFileURL
        guard folder.isFileURL,
              folder.resolvingSymlinksInPath() == folder,
              folder.pathComponents.dropFirst().allSatisfy({ isSafePathComponent($0) }) else {
            throw Failure.unsuitableFolder
        }
        return folder
    }

    static func isSafePathComponent(_ part: String) -> Bool {
        !part.hasPrefix(".") &&
        !blocked.contains(part.lowercased()) &&
        !blockedExtensions.contains((part as NSString).pathExtension.lowercased())
    }

    public static func scan(_ directory: URL, resume: Cursor? = nil) async throws -> Report {
        let folder = try validateDirectory(directory)
        let children = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                     options: .skipsHiddenFiles)
        let relevant = children.filter { url in
            let ext = url.pathExtension.lowercased()
            return sidecars.contains(ext) || mediaType(ext) != nil
        }
        let local = relevant.compactMap { url -> FamilyMember? in
            let family = familyName(url)
            guard !blocked.contains(family), let stamp = fileStamp(url) else { return nil }
            return FamilyMember(url: url, family: family, stamp: stamp)
        }
        let linked = try await mergeLiveCompanions(local)
        let ordered = linked.sorted { ($0.family, $0.stamp.name) < ($1.family, $1.stamp.name) }
        let families = Dictionary(grouping: ordered, by: \.family)
        let entries = ordered.compactMap { file -> Entry? in
            guard !sidecars.contains(file.url.pathExtension.lowercased()), let kind = mediaType(file.url.pathExtension) else {
                return nil
            }
            let group = families[file.family, default: []]
            return Entry(file: file, video: kind.conforms(to: .movie), family: group)
        }
        let inventory = key(ordered.map { [key($0.stamp), $0.family] })
        let window = batch(families: entries.map(\.file.family), inventory: inventory, resume: resume, limit: limit)
        let selected = entries[window.range]
        let sizeCounts = Dictionary(grouping: selected, by: \.bytes).mapValues(\.count)
        var items: [(probe: Probe, fileKey: String)] = []
        var unreadable: [String] = []
        for entry in selected {
            try Task.checkCancellation()
            let hash = sizeCounts[entry.bytes, default: 0] > 1 ? try? fileHash(entry) : nil
            let item = if entry.video { try await movie(entry, hash: hash) } else { await still(entry, hash: hash) }
            if let item, entry.family.allSatisfy({ fileStamp($0.url) == $0.stamp }) {
                items.append((item, key([key(entry.file.stamp), key(entry.family.map(\.stamp))])))
            } else {
                unreadable.append(entry.file.stamp.name)
            }
        }
        var pairs: [Pair] = []
        var audio: [URL: AudioSample] = [:]
        for i in items.indices {
            try Task.checkCancellation()
            for j in items.indices.dropFirst(i + 1) {
                let a = items[i].probe, b = items[j].probe
                guard let evidence = evidence(a, b) else { continue }
                var audioLabel: String?
                if evidence == .similarVideo {
                    for item in [a.item, b.item] where audio[item.url] == nil {
                        audio[item.url] = await audioSample(item.url)
                    }
                    audioLabel = AudioSample.compare(audio[a.item.url]!, audio[b.item.url]!)
                }
                let pairKey = key([items[i].fileKey, items[j].fileKey].sorted() + [evidence.rawValue])
                pairs.append(.init(first: a.item, second: b.item, evidence: evidence, audio: audioLabel, reviewKey: pairKey))
            }
        }
        return .init(reviewedNames: items.map { $0.probe.item.url.lastPathComponent }, unreadableNames: unreadable,
                     skipped: relevant.count - local.count, batchRange: window.range, total: entries.count, cursor: window.current, next: window.next,
                     restarted: window.restarted, pairs: pairs)
    }

    private struct FamilyMember {
        let url: URL
        let family: String
        let stamp: FileStamp
    }

    private struct Entry {
        let file: FamilyMember
        let video: Bool
        let family: [FamilyMember]
        var url: URL { file.url }
        var bytes: Int64 { file.stamp.bytes }
        var companions: [String] { family.filter { $0.url != url }.map(\.stamp.name) }
    }

    static func mediaType(_ ext: String) -> UTType? {
        guard let kind = UTType(filenameExtension: ext.lowercased()),
              kind.conforms(to: .image) || kind.conforms(to: .movie) else { return nil }
        return kind
    }

    static func familyName(_ url: URL) -> String {
        var stem = url.deletingPathExtension()
        if sidecars.contains(url.pathExtension.lowercased()), mediaType(stem.pathExtension) != nil {
            stem = stem.deletingPathExtension()
        }
        return stem.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()
    }

    private struct LiveMember {
        let family: String
        let isVideo: Bool
    }

    /// Live Photo content identifiers can survive renaming either half of a pair.
    /// Read headers/metadata only at this stage; pixel and audio decoding stays in the batch.
    private static func mergeLiveCompanions(_ files: [FamilyMember]) async throws -> [FamilyMember] {
        var identifiers: [String: [LiveMember]] = [:]
        for file in files {
            try Task.checkCancellation()
            let extensionName = file.url.pathExtension.lowercased()
            let isVideo = extensionName == "mov"
            let identifier: UUID?
            if isVideo {
                let asset = AVURLAsset(url: file.url)
                let metadata = (try? await asset.loadMetadata(for: .quickTimeMetadata)) ?? []
                identifier = await LiveContentID.movie(metadata)
            } else if ["jpg", "jpeg", "heic", "heif"].contains(extensionName) {
                identifier = autoreleasepool {
                    guard let source = CGImageSourceCreateWithURL(file.url as CFURL,
                                                                 [kCGImageSourceShouldCache: false] as CFDictionary),
                          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
                    return LiveContentID.still(props)
                }
            } else {
                continue
            }
            if let id = identifier?.uuidString {
                identifiers[id, default: []].append(.init(family: file.family, isVideo: isVideo))
            }
        }
        var aliases: [String: String] = [:]
        func root(_ family: String) -> String {
            var current = family
            while let next = aliases[current] { current = next }
            return current
        }
        for group in identifiers.values where group.contains(where: \.isVideo) && group.contains(where: { !$0.isVideo }) {
            let roots = Set(group.map { root($0.family) })
            guard let first = roots.min() else { continue }
            for other in roots where other != first { aliases[other] = first }
        }
        return files.map { .init(url: $0.url, family: root($0.family), stamp: $0.stamp) }
    }

    private struct Probe {
        let item: Item
        let hash: SHA256.Digest?
        let fingerprint: MediaFingerprint?
    }

    static func fileStamp(_ url: URL) -> FileStamp? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & 0x4000_0000 == 0, info.st_size >= 0 else { return nil }
        return .init(name: url.lastPathComponent, bytes: info.st_size, modified: info.st_mtimespec.tv_sec,
                     nanoseconds: info.st_mtimespec.tv_nsec, inode: info.st_ino, device: info.st_dev)
    }

    static func sha256Digest(of url: URL, expectedStamp: FileStamp) throws -> SHA256.Digest? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        var read = 0
        while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
            read += chunk.count
        }
        guard read == expectedStamp.bytes, fileStamp(url) == expectedStamp else { return nil }
        return hash.finalize()
    }

    private static func fileHash(_ entry: Entry) throws -> SHA256.Digest? {
        try sha256Digest(of: entry.url, expectedStamp: entry.file.stamp)
    }

    private static func still(_ entry: Entry, hash: SHA256.Digest?) async -> Probe? {
        let decoded: (image: CGImage, date: String?)? = autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(entry.url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: MediaFingerprint.stillPixels
                  ] as CFDictionary) else { return nil }
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
            let date = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
            return (image, date)
        }
        guard let decoded else { return nil }
        let inspection = await inspectPhotoLight(decoded.image)
        return .init(item: .init(url: entry.url, bytes: entry.bytes, frames: [.init(image: decoded.image, seconds: nil)],
                                 captureTime: decoded.date, aesthetics: inspection.aesthetics, duration: nil,
                                 companions: entry.companions),
                     hash: hash, fingerprint: .still(decoded.image, feature: inspection.print))
    }

    private static func movie(_ entry: Entry, hash: SHA256.Digest?) async throws -> Probe? {
        let asset = AVURLAsset(url: entry.url)
        guard let duration = try? await asset.load(.duration).seconds,
              duration.isFinite, duration > 0 else { return nil }
        let sample = try await MediaFingerprint.sample(AVAssetImageGenerator(asset: asset), duration: duration)
        guard !sample.images.isEmpty else { return nil }
        return .init(item: .init(url: entry.url, bytes: entry.bytes, frames: sample.images, captureTime: nil,
                                 aesthetics: nil, duration: duration, companions: entry.companions),
                     hash: hash, fingerprint: sample.fingerprint)
    }

    private static func evidence(_ a: Probe, _ b: Probe) -> Evidence? {
        if let hash = a.hash, hash == b.hash { return .sameBytes }
        guard let second = b.fingerprint else { return nil }
        return a.fingerprint?.evidence(comparedTo: second)
    }

    enum AudioSample: Equatable {
        case absent, unavailable, pcm(SHA256.Digest)

        var cacheKey: String {
            switch self {
            case .absent: "absent"
            case .unavailable: "unavailable"
            case .pcm(let digest): "pcm:" + digest.map { String(format: "%02x", $0) }.joined()
            }
        }

        static func compare(_ a: Self, _ b: Self) -> String {
            if a == .unavailable || b == .unavailable { return "Audio sample not verified" }
            if a == .absent && b == .absent { return "No audio in either clip" }
            if a == .absent || b == .absent { return "Only one clip has audio" }
            return a == b ? "Matching decoded audio sample" : "Decoded audio samples do not match exactly"
        }
    }

    static func audioSample(_ url: URL) async -> AudioSample {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return .unavailable }
        if tracks.isEmpty { return .absent }
        guard tracks.count == 1, let track = tracks.first, let reader = try? AVAssetReader(asset: asset) else { return .unavailable }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 22_050, AVNumberOfChannelsKey: 1
        ])
        guard reader.canAdd(output) else { return .unavailable }
        let provider = reader.outputProvider(for: output)
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 8, preferredTimescale: 600))
        var digest = SHA256(), read = 0
        do {
            try reader.start()
            while let sample = try await provider.next() {
                if Task.isCancelled { reader.cancelReading(); return .unavailable }
                let chunk: Data? = sample.withUnsafeSampleBuffer { cmSample in
                    guard let buffer = CMSampleBufferGetDataBuffer(cmSample) else { return nil }
                    let size = CMBlockBufferGetDataLength(buffer)
                    var data = Data(count: size)
                    let status = data.withUnsafeMutableBytes { bytes -> OSStatus in
                        guard let start = bytes.baseAddress else { return -1 }
                        return CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: size, destination: start)
                    }
                    return status == noErr ? data : nil
                }
                guard let chunk else { reader.cancelReading(); return .unavailable }
                digest.update(data: chunk)
                read += chunk.count
            }
        } catch {
            reader.cancelReading()
            return .unavailable
        }
        return reader.status == .completed && read > 0 ? .pcm(digest.finalize()) : .unavailable
    }
}
