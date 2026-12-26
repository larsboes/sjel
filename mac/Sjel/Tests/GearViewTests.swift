import AppKit
import RoomsKit
import RoomsUI
import SjelKit
import SwiftUI
import Testing
@testable import Sjel

/// Draws the wishlist, the packing list and the details form with made-up items.
/// Set `TEST_RUNNER_SJEL_SNAPSHOT_DIR` to keep the images.
@MainActor
struct GearViewTests {
    @Test func drawsTheWishlistThePackingListAndTheForm() throws {
        let item = GearDetailsTests.item
        let items = [
            item("Sample Backpack", ["status": "wishlist", "category": "bags", "priority": 1, "purchase_decision": "Try it in the shop",
                                     "shop_url": "https://example.com"]),
            item("Sample Charger", ["status": "owned", "category": "tech", "packable": "compact", "pack_location": "carry-on",
                                    "weight_g": 120, "trip_types": ["all"]]),
            item("Sample Jacket", ["status": "owned", "category": "clothing", "packable": "bulky", "pack_location": "wearing",
                                   "weight_g": 640, "trip_types": ["city", "winter"]]),
            item("Sample Kettle", ["status": "wishlist", "category": "household"]),
            item("Sample Towel", ["status": "owned", "category": "bathroom", "packable": "yes"]),
        ]
        let folder = FileManager.default.temporaryDirectory.appending(path: "GearViewTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PackingStore(folder.appending(path: "Packing.json"))
        let wish = try #require(items.first { $0.name == "Sample Backpack" })
        for scheme in [ColorScheme.light, .dark] {
            try draw(GearGrid(GearSection.wishes(items.filter { $0.status == "wishlist" }), columns: [GridItem(.adaptive(minimum: 155, maximum: 230))]) { GearCard($0) }
                .padding(), 640, scheme, "gear-wishlist")
            try draw(PackingView(items.filter { $0.status == "owned" }, store: store) { _ in }.padding(), 640, scheme, "gear-packing")
            try draw(GearDetailsSheet(wish, all: items) { _ in }, 460, scheme, "gear-details")
        }
    }

    private func draw(_ view: some View, _ width: CGFloat, _ scheme: ColorScheme, _ name: String) throws {
        let image = try #require(TodaySnapshotTests.render(view, width: width, scheme: scheme))
        #expect(TodaySnapshotTests.colors(in: image) > 8, "\(name) is empty")
        try TodaySnapshotTests.save(image, as: "\(name)-\(scheme == .dark ? "dark" : "light")")
    }
}
