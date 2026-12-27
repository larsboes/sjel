import SwiftUI
import Testing
@testable import SjelKit

@MainActor
struct SurfaceTests {
    /// Cards and tiles draw on each kind of page. SwiftUI counts the rows of a `ForEach` through the types of its modifiers,
    /// so a card surface that contains the tile surface, and the other way round, ends in a stack overflow.
    @Test(arguments: [true, false], [0.2, 1.0])
    func cardsAndTilesDraw(onBackdrop: Bool, opacity: Double) {
        for scheme in [ColorScheme.light, .dark] {
            let page = VStack {
                ForEach(0..<2) { _ in SjelCard { Text("Card") } }
                ForEach(0..<2) { _ in Text("Tile").sjelTileSurface() }
            }
            .frame(width: 240)
            .environment(\.sjelCardOpacity, opacity)
            .environment(\.colorScheme, scheme)
            .environment(\.isOnSjelBackdrop, onBackdrop)
            #expect((ImageRenderer(content: page).cgImage?.height ?? 0) > 80)
        }
    }
}
