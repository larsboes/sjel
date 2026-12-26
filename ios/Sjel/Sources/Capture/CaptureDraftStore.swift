import Foundation
import OSLog

/// The photos and rows of the review tray, in the app's own container. They leave it only through a save into the vault.
///
/// A photo is written before anything else happens to it. A photo without a row comes back as a new row, so a crash
/// between the two writes loses nothing.
actor CaptureDraftStore {
    private struct Index: Codable {
        var drafts: [CaptureDraft]
        /// Files that the owner deleted or saved. They must not come back as new rows.
        var removed: Set<String> = []
    }

    private static let derived = "-derived"
    nonisolated let root: URL
    private var removed: Set<String> = []
    private var index: URL { root.appending(path: "drafts.json") }

    static let phone = CaptureDraftStore(root: .applicationSupportDirectory.appending(path: "CaptureDrafts", directoryHint: .isDirectory))

    init(root: URL) { self.root = root }

    nonisolated func url(_ file: String) -> URL { root.appending(path: "Photos").appending(path: file) }

    /// Stores a photo under a new name. The camera and the library give several image formats, so the ending says none.
    /// `isDerived` marks a part or a cutout of another photo, which needs no rescue.
    func add(_ photo: Data, isDerived: Bool = false) throws -> String {
        try prepare()
        let name = "\(UUID().uuidString)\(isDerived ? Self.derived : "").photo"
        try write(photo, to: url(name))
        return name
    }

    /// The saved rows, oldest first, plus a row for each photo that has none.
    /// Throws when the rows exist but cannot be read now, for example on a locked iPhone. Nothing is changed then.
    func load() throws -> [CaptureDraft] {
        let files = FileManager.default
        var saved = Index(drafts: [])
        if files.fileExists(atPath: index.path) {
            let data = try Data(contentsOf: index)
            do {
                saved = try JSONDecoder().decode(Index.self, from: data)
            } catch {
                // Kept for a repair. The photos come back as new rows.
                Logger(subsystem: "io.github.larsboes.sjel", category: "capture").error("Unreadable drafts: \(error.localizedDescription)")
                try? files.moveItem(at: index, to: root.appending(path: "drafts-unreadable-\(scanStamp()).json"))
            }
        }
        // A folder that cannot be read is not an empty one. Its rows would be dropped with their names.
        let folder = root.appending(path: "Photos")
        let photos = files.fileExists(atPath: folder.path)
            ? try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) : []
        removed = saved.removed
        deleteRemoved()
        let present = Set(photos.map(\.lastPathComponent)).subtracting(saved.removed)
        var drafts = saved.drafts.compactMap { draft in
            var draft = draft
            if let cutout = draft.cutout, !present.contains(cutout) {
                draft.cutout = nil
                draft.usesCutout = false
            }
            if draft.isSaving {
                draft.isSaving = false
                draft.isChecked = false
                draft.problem = "Sjel closed while it saved this. Look for it in the vault before you save it again."
            }
            return draft.photos.contains { present.contains($0.file) } ? draft : nil
        }
        let known = Set(drafts.flatMap(\.allFiles)).union(removed)
        let unknown = photos.filter { !known.contains($0.lastPathComponent) }
        let lost = unknown.filter { !$0.lastPathComponent.contains(Self.derived) }.map { url in
            CaptureDraft(taken: (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .now, files: [url.lastPathComponent])
        }
        removed.formUnion(unknown.map(\.lastPathComponent).filter { $0.contains(Self.derived) })
        deleteRemoved()
        drafts += lost.sorted { $0.taken < $1.taken }
        return drafts
    }

    /// Writes the rows, then deletes the files that none of them needs any more.
    func save(_ drafts: [CaptureDraft], removing files: Set<String>) throws {
        try prepare()
        removed.formUnion(files.subtracting(drafts.flatMap(\.allFiles)))
        try write(JSONEncoder().encode(Index(drafts: drafts, removed: removed)), to: index)
        deleteRemoved()
    }

    private func deleteRemoved() {
        removed = removed.filter { file in
            try? FileManager.default.removeItem(at: url(file))
            return FileManager.default.fileExists(atPath: url(file).path)
        }
    }

    private func prepare() throws {
        try FileManager.default.createDirectory(at: root.appending(path: "Photos"), withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        var folder = root, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    /// `completeFileProtectionUnlessOpen` still allows a write when the iPhone locks right after a photo.
    private func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}
