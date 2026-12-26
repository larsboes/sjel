import Foundation
import RoomsKit

/// Raw captures in this app's container. `CaptureFiles` owns the layout. The Mac pulls them with `devicectl`.
struct CaptureStore: Sendable {
    let root: URL

    static let phone = CaptureStore(
        root: URL(filePath: NSHomeDirectory()).appending(path: CaptureFiles.phoneRoot, directoryHint: .isDirectory)
    )

    /// Moves a finished recording into place and writes its manifest last.
    /// Replaces a capture with the same stamp, as the vault save does with the scan. A failure leaves no half capture.
    func install(_ source: URL, kind: String, owner: String, stamp: String, manifestName: String, manifest: Data) throws {
        let files = FileManager.default
        let parent = root.appending(path: kind).appending(path: owner, directoryHint: .isDirectory)
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var captures = root
        try captures.setResourceValues(excluded)

        let target = parent.appending(path: stamp, directoryHint: .isDirectory)
        if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
        do {
            try files.moveItem(at: source, to: target)
            try manifest.write(to: target.appending(path: manifestName), options: .atomic)
        } catch {
            try? files.removeItem(at: target)
            removeIfEmpty(parent)
            throw error
        }
    }

    /// Keeps the photos of one Object Capture session. `images` is moved, not copied.
    /// - Returns: the number of photos kept.
    @discardableResult
    func keepItemPhotos(_ images: URL, item: String, stamp: String) throws -> Int {
        let files = FileManager.default
        let count = try files.contentsOfDirectory(at: images, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]).count
        guard count > 0 else { return 0 }
        let staging = images.deletingLastPathComponent()
            .appending(path: "item-capture-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        try files.moveItem(at: images, to: staging.appending(path: CaptureFiles.itemImages, directoryHint: .isDirectory))
        try install(
            staging, kind: CaptureFiles.items, owner: item, stamp: stamp, manifestName: CaptureFiles.itemManifest,
            manifest: Self.encoder.encode(ItemCaptureManifest(item: item, stamp: stamp, image_count: count))
        )
        return count
    }

    /// Newest first.
    func list() -> [StoredCapture] {
        [(CaptureFiles.rooms, CaptureFiles.captureManifest), (CaptureFiles.items, CaptureFiles.itemManifest)]
            .flatMap { kind, manifest in
                Self.folders(in: root.appending(path: kind)).flatMap { owner in
                    Self.folders(in: owner).map { folder in
                        StoredCapture(
                            kind: kind, owner: owner.lastPathComponent, stamp: folder.lastPathComponent, folder: folder,
                            bytes: Self.size(of: folder),
                            isComplete: FileManager.default.fileExists(atPath: folder.appending(path: manifest).path)
                        )
                    }
                }
            }
            .sorted { ($0.stamp, $0.owner) > ($1.stamp, $1.owner) }
    }

    func delete(_ capture: StoredCapture) throws {
        try FileManager.default.removeItem(at: capture.folder)
        removeIfEmpty(capture.folder.deletingLastPathComponent())
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private func removeIfEmpty(_ folder: URL) {
        if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private static func folders(in folder: URL) -> [URL] {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
    }

    private static func size(of folder: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            total += Int64((try? file.resourceValues(forKeys: keys).totalFileAllocatedSize) ?? 0)
        }
        return total
    }
}

struct StoredCapture: Identifiable, Sendable, Equatable {
    /// `CaptureFiles.rooms` or `CaptureFiles.items`.
    let kind: String
    let owner: String
    let stamp: String
    let folder: URL
    let bytes: Int64
    /// False when the app stopped before it wrote the manifest. The Mac ignores such a capture.
    let isComplete: Bool

    var id: String { "\(kind)/\(owner)/\(stamp)" }
}
