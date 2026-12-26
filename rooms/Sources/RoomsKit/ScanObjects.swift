import Foundation

/// The `objects.json` contract shared by iPhone RoomPlan capture and Mac furniture matching.
/// Dimensions are width, height and depth in metres.
public struct ScanObject: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let category: String
    public let confidence: String
    public let dimensions_m: [Double]
    public var source_id: String?

    public init(
        id: String,
        category: String,
        confidence: String,
        dimensions_m: [Double],
        source_id: String? = nil
    ) {
        self.id = id
        self.category = category
        self.confidence = confidence
        self.dimensions_m = dimensions_m
        self.source_id = source_id
    }

    public var widthCM: Int { Int((dimensions_m[0] * 100).rounded()) }
    public var heightCM: Int { Int((dimensions_m[1] * 100).rounded()) }
    public var depthCM: Int { Int((dimensions_m[2] * 100).rounded()) }
}

public struct ScanObjects: Codable, Sendable {
    public let objects: [ScanObject]
    private let units = "meters"
    private enum CodingKeys: String, CodingKey { case objects, units }

    public init(objects: [ScanObject]) throws {
        var ids = Set<String>()
        var sources = Set<String>()
        for object in objects {
            guard !object.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !object.category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ScanFormatError("An object is missing its ID or category.")
            }
            guard ids.insert(object.id).inserted else {
                throw ScanFormatError("Duplicate object ID ‘\(object.id)’.")
            }
            if let source = object.source_id, !sources.insert(source).inserted {
                throw ScanFormatError("Duplicate source ID on ‘\(object.id)’.")
            }
            guard object.dimensions_m.count == 3, object.dimensions_m.allSatisfy({
                $0.isFinite && $0 >= 0 && $0 * 100 < Double(Int32.max)
            }) else {
                throw ScanFormatError("‘\(object.id)’ needs three finite, nonnegative measurements in metres.")
            }
        }
        self.objects = objects
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if let units = try fields.decodeIfPresent(String.self, forKey: .units), units != "meters" {
            throw ScanFormatError("Unsupported measurement units ‘\(units)’.")
        }
        try self.init(objects: fields.decode([ScanObject].self, forKey: .objects))
    }
}

public struct ScanFormatError: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}
