import RoomsKit
import SjelKit

/// Made-up items. The ID is the name, so a test can name an item in both ways.
func sampleItem(_ name: String, _ fields: [String: RecordValue] = [:]) -> GearItem {
    GearItem(SharedRecord(id: name, name: name, revision: "1", fields: fields))
}

/// Sorted by name, as the store gives them.
func sampleGear(_ fields: [String: [String: RecordValue]]) -> [GearItem] {
    fields.map { sampleItem($0, $1) }.sorted { $0.name < $1.name }
}
