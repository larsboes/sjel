import Foundation

/// Where raw captures live. They hold private images and are large, so they never go into the vault, iCloud or git.
///
/// Both roots use the same layout below them:
/// `Rooms/<flat>/<stamp>/` and `Items/<item>/<yyyy-MM-dd_HHmm>/Images/`.
/// `<stamp>` is the name of the matching scan folder in `Areas/Housing/<flat>/Scans/`.
public enum CaptureFiles {
    /// Relative to the iPhone app's data container.
    public static let phoneRoot = "Documents/Captures"
    /// Relative to the Mac user's `Library/Application Support`.
    public static let macRoot = "Sjel/Captures"
    public static let rooms = "Rooms"
    public static let items = "Items"

    /// Written last by the iPhone. A room capture without it is incomplete.
    public static let captureManifest = "capture.json"
    /// Nerfstudio dataset: camera-to-world matrices, camera axes x right, y up, z back, in metres.
    public static let transforms = "transforms.json"
    public static let images = "images"
    /// Coloured seed points in the same coordinates as `transforms.json`. Optional.
    public static let points = "points.ply"

    /// Written last by the Mac trainer. A splat without it is incomplete.
    public static let splatManifest = "splat.json"
    public static let splat = "splat.ply"
    /// Written last by the iPhone into an item capture folder, beside `Images/`.
    public static let itemManifest = "item.json"
    public static let itemImages = "Images"
}

/// `capture.json`: one recorded room walk.
public struct RoomCaptureManifest: Codable, Sendable, Equatable {
    public static let currentFormat = "sjel-room-capture/1"
    public let format: String
    public let flat: String
    public let stamp: String
    public let device: String
    public let frame_count: Int
    /// True when `points.ply` comes from LiDAR depth.
    public let has_depth: Bool
    /// Column-major 4×4 rigid transform from capture coordinates to the saved room model.
    /// Identity for one room. `StructureBuilder` can move the rooms of a structure.
    public let room_from_capture: [Double]
    /// How far `room_from_capture` puts the worst matched wall, opening or object from its place in the saved
    /// model, in metres. 0 for a single room. Nil when nothing matched, so the alignment is unknown.
    public let alignment_error_m: Double?

    public static let identity: [Double] = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]

    public init(flat: String, stamp: String, device: String, frame_count: Int, has_depth: Bool,
                room_from_capture: [Double] = Self.identity, alignment_error_m: Double? = nil) throws {
        self.format = Self.currentFormat
        self.flat = flat
        self.stamp = stamp
        self.device = device
        self.frame_count = frame_count
        self.has_depth = has_depth
        self.room_from_capture = room_from_capture
        self.alignment_error_m = alignment_error_m
        try validate()
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        format = try fields.decode(String.self, forKey: .format)
        flat = try fields.decode(String.self, forKey: .flat)
        stamp = try fields.decode(String.self, forKey: .stamp)
        device = try fields.decode(String.self, forKey: .device)
        frame_count = try fields.decode(Int.self, forKey: .frame_count)
        has_depth = try fields.decode(Bool.self, forKey: .has_depth)
        room_from_capture = try fields.decode([Double].self, forKey: .room_from_capture)
        alignment_error_m = try fields.decodeIfPresent(Double.self, forKey: .alignment_error_m)
        try validate()
    }

    private func validate() throws {
        guard format == Self.currentFormat else { throw ScanFormatError("Unsupported capture format ‘\(format)’.") }
        guard frame_count >= 0 else { throw ScanFormatError("The capture has a negative frame count.") }
        guard room_from_capture.count == 16, room_from_capture.allSatisfy(\.isFinite) else {
            throw ScanFormatError("The capture transform needs 16 finite numbers.")
        }
        if let alignment_error_m, !(alignment_error_m.isFinite && alignment_error_m >= 0) {
            throw ScanFormatError("The alignment error must be a finite distance of 0 or more.")
        }
    }
}

/// `splat.json`: a trained splat. `splat.ply` is in the coordinates of the saved room model, in metres, y up.
public struct RoomSplatManifest: Codable, Sendable, Equatable {
    public static let currentFormat = "sjel-room-splat/1"
    public let format: String
    public let flat: String
    public let stamp: String
    public let trainer: String
    public let iterations: Int
    public let splat_count: Int
    /// Mean PSNR in dB on views left out of training. Nil when none were left out.
    public let held_out_psnr: Double?

    public init(flat: String, stamp: String, trainer: String, iterations: Int, splat_count: Int,
                held_out_psnr: Double? = nil) {
        self.format = Self.currentFormat
        self.flat = flat
        self.stamp = stamp
        self.trainer = trainer
        self.iterations = iterations
        self.splat_count = splat_count
        self.held_out_psnr = held_out_psnr
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        format = try fields.decode(String.self, forKey: .format)
        guard format == Self.currentFormat else { throw ScanFormatError("Unsupported splat format ‘\(format)’.") }
        flat = try fields.decode(String.self, forKey: .flat)
        stamp = try fields.decode(String.self, forKey: .stamp)
        trainer = try fields.decode(String.self, forKey: .trainer)
        iterations = try fields.decode(Int.self, forKey: .iterations)
        splat_count = try fields.decode(Int.self, forKey: .splat_count)
        held_out_psnr = try fields.decodeIfPresent(Double.self, forKey: .held_out_psnr)
    }
}

/// `item.json`: the photos of one Object Capture session, kept for a rebuild at higher detail on the Mac.
public struct ItemCaptureManifest: Codable, Sendable, Equatable {
    public static let currentFormat = "sjel-item-capture/1"
    public let format: String
    public let item: String
    public let stamp: String
    public let image_count: Int

    public init(item: String, stamp: String, image_count: Int) {
        self.format = Self.currentFormat
        self.item = item
        self.stamp = stamp
        self.image_count = image_count
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        format = try fields.decode(String.self, forKey: .format)
        guard format == Self.currentFormat else { throw ScanFormatError("Unsupported item format ‘\(format)’.") }
        item = try fields.decode(String.self, forKey: .item)
        stamp = try fields.decode(String.self, forKey: .stamp)
        image_count = try fields.decode(Int.self, forKey: .image_count)
    }
}
