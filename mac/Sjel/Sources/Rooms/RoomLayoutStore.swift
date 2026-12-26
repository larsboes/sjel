import Foundation
import Spatial

/// One furniture piece placed inside a room layout plan (coordinates relative to `room.bounds.center` in metres).
struct PlacedFurniturePiece: Identifiable, Codable, Sendable, Equatable {
    var id: UUID = UUID()
    var label: String
    var vaultItemName: String?
    var widthCM: Int
    var depthCM: Int
    var heightCM: Int?
    var offsetX: Double
    var offsetZ: Double
    var yawDegrees: Double
}

/// A named multi-piece furniture layout saved alongside a room scan (`layouts.json`).
struct SavedRoomLayout: Identifiable, Codable, Sendable, Equatable {
    var id: UUID = UUID()
    var name: String
    var pieces: [PlacedFurniturePiece]
    var updatedAt: Date = Date()
}

/// Persists named furniture layouts inside a scan folder (`layouts.json`).
enum RoomLayoutStore {
    static func fileURL(in scanFolder: URL) -> URL {
        scanFolder.appending(path: "layouts.json")
    }

    /// Empty only when there is no file. Throws when the file exists but cannot be read, so nobody saves over it.
    static func load(in scanFolder: URL) throws -> [SavedRoomLayout] {
        let data: Data
        do { data = try Data(contentsOf: fileURL(in: scanFolder)) } catch CocoaError.fileReadNoSuchFile { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([SavedRoomLayout].self, from: data)
    }

    /// Adds a layout, newest first. One with the same name is replaced. Returns all layouts.
    static func add(_ name: String, pieces: [PlacedFurniturePiece], in scanFolder: URL) throws -> [SavedRoomLayout] {
        let others = try load(in: scanFolder).filter { $0.name.caseInsensitiveCompare(name) != .orderedSame }
        let layouts = [SavedRoomLayout(name: name, pieces: pieces)] + others
        try save(layouts, in: scanFolder)
        return layouts
    }

    static func save(_ layouts: [SavedRoomLayout], in scanFolder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(layouts)
        try data.write(to: fileURL(in: scanFolder), options: .atomic)
    }
}

/// Evaluates a multi-piece room layout, checking room bounds, existing scanned furniture,
/// door swings, AND pairwise collisions between placed pieces.
enum RoomLayoutEvaluator {
    struct EvaluatedPiece: Identifiable, Sendable, Equatable {
        let piece: PlacedFurniturePiece
        let preview: PlacementPreviewBox
        var id: UUID { piece.id }
    }

    static func evaluate(
        _ pieces: [PlacedFurniturePiece],
        in room: RoomGeometry,
        checkObstacles: Bool = true
    ) -> [EvaluatedPiece] {
        var previews = pieces.map { piece in
            RoomClearanceEvaluator.placementPreview(
                id: piece.id.uuidString,
                name: piece.label,
                widthCM: piece.widthCM,
                depthCM: piece.depthCM,
                heightCM: piece.heightCM,
                in: room,
                offsetX: piece.offsetX,
                offsetZ: piece.offsetZ,
                yawDegrees: piece.yawDegrees,
                checkObstacles: checkObstacles
            )
        }

        // Collisions between placed pieces.
        let boxes = previews.map(FloorBox.init)
        for i in previews.indices {
            for j in previews.indices where i != j {
                if boxes[i].overlaps(boxes[j]) {
                    let existing = previews[i]
                    previews[i] = PlacementPreviewBox(
                        label: existing.label,
                        center: existing.center,
                        extents: existing.extents,
                        pose: existing.pose,
                        status: .blocked,
                        rotated90Degrees: existing.rotated90Degrees,
                        yawDegrees: existing.yawDegrees,
                        statusReason: "Overlaps \(pieces[j].label) in this layout.",
                        fitCheck: existing.fitCheck
                    )
                    break
                }
            }
        }

        return zip(pieces, previews).map { EvaluatedPiece(piece: $0, preview: $1) }
    }
}
