import Foundation
import RoomsKit
import simd

/// One linked item with a 3D model, placed at the object RoomPlan detected.
struct OwnItemPlacement: Identifiable, Sendable, Equatable {
    /// Identifies the rotation choice: the link and the model file.
    let id: String
    let name: String
    let modelURL: URL
    let volume: DetectedObjectVolume
    /// Quarter turns the owner added to the automatic choice, 0 to 3.
    var extraTurns: Int
}

/// What Rooms knows about one linked object and its item model.
struct OwnItemEntry: Identifiable, Sendable, Equatable {
    enum State: Sendable, Equatable {
        case placed(OwnItemPlacement)
        case noModel
        /// The scan has no measured position for the object.
        case noPosition
    }
    /// The item's `scan_object` link: `<flat>/<stamp>/<object id>`.
    let id: String
    let name: String
    let state: State

    static func entries(flat: String, stamp: String, objects: [ScanObject], items: [GearItem],
                        geometry: RoomGeometry?, turns: [String: Int]) -> [OwnItemEntry] {
        objects.compactMap { object in
            let link = "\(flat)/\(stamp)/\(object.id)"
            guard let item = items.first(where: { $0.scanObject == link }) else { return nil }
            guard let model = item.modelURL else { return OwnItemEntry(id: link, name: item.name, state: .noModel) }
            guard let volume = object.source_id.flatMap({ geometry?.detectedObjects[$0] }) else {
                return OwnItemEntry(id: link, name: item.name, state: .noPosition)
            }
            // A new model file can face another way, so it starts without the old rotation.
            let id = "\(link)|\(model.lastPathComponent)"
            return OwnItemEntry(id: link, name: item.name, state: .placed(OwnItemPlacement(
                id: id, name: item.name, modelURL: model, volume: volume, extraTurns: turns[id] ?? 0)))
        }
    }
}

/// The owner's rotation choices. They are display settings, so they stay in the app's defaults and not in the note.
enum OwnItemTurns {
    static let defaultsName = "rooms.ownItemTurns"

    static func read(_ defaults: UserDefaults = .standard) -> [String: Int] {
        (defaults.dictionary(forKey: defaultsName) as? [String: Int]) ?? [:]
    }

    /// Adds one quarter turn to a placement and returns all choices.
    static func rotate(_ placementID: String, in defaults: UserDefaults = .standard) -> [String: Int] {
        var turns = read(defaults)
        let next = ((turns[placementID] ?? 0) + 1) % 4
        turns[placementID] = next == 0 ? nil : next
        defaults.set(turns, forKey: defaultsName)
        return turns
    }
}

enum OwnItemPose {
    /// Object Capture does not know the front of an object. Compare the footprints and turn the model by 90°
    /// when that fits the box better. A half turn has the same footprint, so the owner chooses that one.
    static func automaticTurns(modelWidth: Float, modelDepth: Float, boxWidth: Float, boxDepth: Float) -> Int {
        let straight = abs(modelWidth - boxWidth) + abs(modelDepth - boxDepth)
        let turned = abs(modelWidth - boxDepth) + abs(modelDepth - boxWidth)
        return turned < straight ? 1 : 0
    }

    /// Rotation of the box around the vertical axis, in radians.
    static func yaw(of volume: DetectedObjectVolume) -> Float {
        let x = volume.pose.rotation.quaternion.act(SIMD3<Double>(1, 0, 0))
        return Float(atan2(-x.z, x.x))
    }
}
