import Foundation
import RealityKit
import RoomsKit
import SjelKit

/// The photos of one Object Capture session, kept on this Mac.
struct ItemCapture: Sendable, Equatable {
    let item: String
    let stamp: String
    let images: URL
    let imageCount: Int

    /// The newest complete capture of an item, or nil.
    static func newest(for item: String, root: URL = RoomCaptureStore.defaultRoot) -> ItemCapture? {
        let captures = RoomCaptureStore.folders(in: root.appending(path: CaptureFiles.items).appending(path: item))
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for folder in captures {
            let images = folder.appending(path: CaptureFiles.itemImages)
            if let manifest = try? RoomCaptureStore.decode(ItemCaptureManifest.self, folder.appending(path: CaptureFiles.itemManifest)),
               manifest.item == item, FileManager.default.fileExists(atPath: images.path) {
                return ItemCapture(item: item, stamp: folder.lastPathComponent, images: images, imageCount: manifest.image_count)
            }
        }
        return nil
    }
}

enum ItemRebuildError: LocalizedError, Equatable {
    case unsupported
    case alreadyExists(String)
    case noModel

    var errorDescription: String? {
        switch self {
        case .unsupported: "This Mac cannot build 3D models from photos."
        case .alreadyExists(let name): "\(name) exists already. Sjel does not replace it."
        case .noModel: "The photos did not give a model."
        }
    }
}

enum ItemRebuild {
    enum Detail: String, CaseIterable, Identifiable, Sendable {
        case medium = "Medium"
        case full = "Full"
        var id: String { rawValue }
        var request: PhotogrammetrySession.Request.Detail { self == .medium ? .medium : .full }
    }

    /// Sorts after the iPhone's `<item> <yyyy-MM-dd>.usdz`, so the item shows this model.
    static func fileName(item: String, day: String) -> String { "\(item) \(day)_detailed.usdz" }

    /// The local calendar day as `yyyy-MM-dd`.
    static func day(_ date: Date = .now, timeZone: TimeZone = .current) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day())
    }

    /// Builds the model in a new temporary folder. The caller removes the folder.
    @concurrent
    static func build(_ capture: ItemCapture, detail: Detail,
                      onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard PhotogrammetrySession.isSupported else { throw ItemRebuildError.unsupported }
        let work = FileManager.default.temporaryDirectory.appending(path: "sjel-rebuild-\(UUID())")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        do {
            let output = work.appending(path: "model.usdz")
            let session = SessionBox(try PhotogrammetrySession(input: capture.images))
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try session.value.process(requests: [.modelFile(url: output, detail: detail.request)])
                events: for try await event in session.value.outputs {
                    switch event {
                    case .requestProgress(_, let fraction): onProgress(fraction)
                    case .requestError(_, let error): throw error
                    case .processingCancelled: throw CancellationError()
                    case .processingComplete: break events
                    default: break
                    }
                }
                try Task.checkCancellation()
            } onCancel: {
                session.value.cancel()
            }
            guard FileManager.default.fileExists(atPath: output.path) else { throw ItemRebuildError.noModel }
            return output
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    /// Where the model goes. Call it before a long build: it refuses when the file is there already.
    static func destination(item: String, day: String, vault: URL) throws -> URL {
        let name = fileName(item: item, day: day)
        let url = vault.appending(path: "Atlas/Items/Assets").appending(path: item).appending(path: name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw ItemRebuildError.alreadyExists(name) }
        return url
    }

    /// Copies the model beside the item's other files, where the item finds it. Never replaces a file.
    @discardableResult
    static func store(_ model: URL, item: String, day: String, vault: URL) throws -> URL {
        let target = try destination(item: item, day: day, vault: vault)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        // copyItem fails when the target exists.
        try FileManager.default.copyItem(at: model, to: target)
        return target
    }
}

/// `PhotogrammetrySession` is not Sendable, but `cancel()` is made for calls from another thread.
private final class SessionBox: @unchecked Sendable {
    let value: PhotogrammetrySession
    init(_ value: PhotogrammetrySession) { self.value = value }
}
