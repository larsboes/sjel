import Foundation
import SjelKit

/// The values of a new item. An empty optional value leaves its field out.
public struct NewItem: Sendable, Equatable {
    /// Also the name of the folder with its photos, so it must already be safe for a file and a link.
    public var name: String
    public var status: String
    public var category: String
    public var summary: String
    public var brand: String
    public var size: String
    public var color: String
    public var barcode: String
    /// The room that holds the item.
    public var location: String
    /// The name of the shelf or box that holds the item. Several items can name the same one.
    public var container: String

    public init(name: String, status: String, category: String, summary: String = "", brand: String = "",
                size: String = "", color: String = "", barcode: String = "", location: String = "", container: String = "") {
        self.name = name
        self.status = status
        self.category = category
        self.summary = summary
        self.brand = brand
        self.size = size
        self.color = color
        self.barcode = barcode
        self.location = location
        self.container = container
    }

    public func values(day: String) -> [String: RecordValue] {
        [
            "status": status, "category": category, "summary": summary, "brand": brand, "size": size, "color": color,
            "barcode": barcode, "location": location, "container": container, "added": day,
        ]
        .mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty }.mapValues(RecordValue.text)
    }

    /// The text of the record. `photos` and `documents` are embeds, such as `![[Atlas/Items/Assets/Lamp/Lamp 2026-01-02.jpg]]`.
    public static func text(photos: [String] = [], documents: [String] = []) -> String {
        [("Photos", photos), ("Documents", documents)].filter { !$0.1.isEmpty }
            .map { section, embeds in (["## \(section)"] + embeds).joined(separator: "\n\n") + "\n" }.joined(separator: "\n")
    }
}
