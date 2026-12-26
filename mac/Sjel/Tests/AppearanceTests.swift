import Testing
@testable import Sjel

/// The owner's glass settings, and the limits that keep text readable.
struct AppearanceTests {
    @Test func cardOpacityStaysInRange() {
        #expect(CardOpacity.resolved(0.7, on: .clear, scheme: .light) == 0.7)
        #expect(CardOpacity.resolved(0, on: .clear, scheme: .dark) == 0)
        // Dark text needs some fill behind it.
        #expect(CardOpacity.resolved(0, on: .clear, scheme: .light) == 0.5)
        #expect(CardOpacity.resolved(3, on: .subtle, scheme: .light) == 1)
    }

    @Test func solidWindowHasSolidCards() {
        #expect(CardOpacity.resolved(0.5, on: .solid, scheme: .dark) == 1)
    }

    @Test func defaultsAreValid() {
        #expect(CardOpacity.range(for: .dark).contains(CardOpacity.standard))
        #expect(WindowGlass.standard != .solid)
    }
}
