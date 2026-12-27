import SwiftUI
import XCTest

@MainActor
final class WristButtonRowTests: XCTestCase {
    func testButtonsStackWhenTheLabelsDoNotFit() throws {
        for size in [DynamicTypeSize.large, .accessibility2] {
            for labels in [["Focus", "Study", "Relax"], ["Great", "Good", "Okay"]] {
                let row = WristButtonRow {
                    ForEach(labels, id: \.self) { title in
                        Button(title) {}.font(.caption2.weight(.medium)).buttonStyle(.glass)
                    }
                }
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                .background(.black)
                let wide = try XCTUnwrap(ImageRenderer(content: row).uiImage)
                let narrow = try XCTUnwrap(ImageRenderer(content: row.frame(width: 148)).uiImage)
                if wide.size.width > narrow.size.width {
                    XCTAssertGreaterThan(narrow.size.height, wide.size.height * 2)
                } else {
                    XCTAssertEqual(narrow.size.height, wide.size.height, accuracy: 1)
                }
                let picture = XCTAttachment(image: narrow)
                picture.name = "\(labels[0])-\(size)"
                picture.lifetime = .keepAlways
                add(picture)
            }
        }
    }
}
