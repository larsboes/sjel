import SjelKit
import SwiftUI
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

    @MainActor @Test func appearancePreview() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for scheme in [ColorScheme.light, .dark] {
            let opacity = CardOpacity.resolved(CardOpacity.standard, on: .standard, scheme: scheme)
            let form = Form { AppearanceSettingsSection() }
                .formStyle(.grouped)
                .defaultAppStorage(defaults)
                .environment(\.sjelCardOpacity, opacity)
                .frame(height: 720)
            let image = try #require(TodaySnapshotTests.render(form, width: 620, scheme: scheme))
            #expect(TodaySnapshotTests.colors(in: image) > 20)
            try TodaySnapshotTests.save(image, as: "appearance-\(scheme)")
        }
    }

    @Test func defaultsAreValid() {
        #expect(CardOpacity.range(for: .dark).contains(CardOpacity.standard))
        #expect(WindowGlass.standard != .solid)
    }
}
