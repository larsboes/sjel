import SwiftUI
import Testing
@testable import SjelKit

@Suite("Design tokens")
struct SjelTokenTests {
    static let appearances: [(ColorScheme, ColorSchemeContrast)] =
        [(.light, .standard), (.light, .increased), (.dark, .standard), (.dark, .increased)]

    /// WCAG relative luminance contrast.
    private func ratio(_ a: Color.Resolved, _ b: Color.Resolved) -> Double {
        func luminance(_ c: Color.Resolved) -> Double {
            0.2126 * Double(c.linearRed) + 0.7152 * Double(c.linearGreen) + 0.0722 * Double(c.linearBlue)
        }
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    @Test("Every surface is opaque and keeps full-strength text readable", arguments: appearances)
    func opaque(scheme: ColorScheme, contrast: ColorSchemeContrast) {
        let text = Color.Resolved(red: scheme == .dark ? 1 : 0, green: scheme == .dark ? 1 : 0, blue: scheme == .dark ? 1 : 0)
        for surface in SjelSurface.allCases {
            #expect(surface.resolved(scheme, contrast: contrast).opacity == 1)
        }
        for surface in [SjelSurface.canvas, .card, .inset] {
            #expect(ratio(surface.resolved(scheme, contrast: contrast), text) >= 7)
        }
    }

    @Test("Increased contrast gives the card a visible outline", arguments: [ColorScheme.light, .dark])
    func outline(scheme: ColorScheme) {
        func border(_ contrast: ColorSchemeContrast) -> Double {
            ratio(SjelSurface.border.resolved(scheme, contrast: contrast), SjelSurface.card.resolved(scheme, contrast: contrast))
        }
        #expect(border(.increased) >= 3)
        #expect(border(.increased) > border(.standard))
    }

    @Test("Secondary text is readable on every surface", arguments: appearances)
    func secondaryText(scheme: ColorScheme, contrast: ColorSchemeContrast) {
        for surface in [SjelSurface.canvas, .card, .inset] {
            #expect(ratio(SjelText.secondary.resolved(scheme, contrast: contrast), surface.resolved(scheme, contrast: contrast)) >= 4.5)
        }
    }

    @Test("The accent is readable as text and under its label", arguments: [ColorScheme.light, .dark])
    func accent(scheme: ColorScheme) throws {
        let accent = try Self.accent(scheme)
        #expect(ratio(accent, SjelText.onAccent.resolved(scheme, contrast: .standard)) >= 4.5)
        for surface in [SjelSurface.canvas, .card, .inset] {
            #expect(ratio(accent, surface.resolved(scheme, contrast: .standard)) >= 4.5)
        }
    }

    /// Text, supporting text and the accent sit on the backdrop itself and on its tiles.
    @Test("Everything on the backdrop and its tiles is readable", arguments: [ColorScheme.light, .dark], SjelBackdrop.allCases)
    func backdrop(scheme: ColorScheme, backdrop: SjelBackdrop) throws {
        let text = Color.Resolved(red: scheme == .dark ? 1 : 0, green: scheme == .dark ? 1 : 0, blue: scheme == .dark ? 1 : 0)
        let tiles = [false, true].map { SjelBackdrop.tile(scheme, isOpen: $0) }, accent = try Self.accent(scheme)
        for color in backdrop.colors(scheme) {
            let onTiles = tiles.map { tile in
                func over(_ top: Float, _ bottom: Float) -> Float { top * tile.opacity + bottom * (1 - tile.opacity) }
                return Color.Resolved(red: over(tile.red, color.red), green: over(tile.green, color.green), blue: over(tile.blue, color.blue))
            }
            for surface in [color] + onTiles {
                #expect(ratio(text, surface) >= 7)
                #expect(ratio(SjelText.secondary.resolved(scheme, contrast: .standard), surface) >= 4.5)
                #expect(ratio(accent, surface) >= 4.5)
                for preset in SjelAccentPreset.allCases {
                    #expect(ratio(preset.color(for: scheme).resolve(in: EnvironmentValues()), surface) >= 4.5)
                }
            }
        }
    }

    @Test("Seasonal stops follow daylight and blend through midnight")
    func solarStops() {
        let calendar = Calendar(identifier: .gregorian)
        let summer = SjelBackdrop.solarHours(for: Date(timeIntervalSince1970: 172 * 86400), calendar: calendar)
        let winter = SjelBackdrop.solarHours(for: Date(timeIntervalSince1970: 355 * 86400), calendar: calendar)
        #expect(summer.sunrise < winter.sunrise)
        #expect(summer.sunset > winter.sunset)
        for scheme in [ColorScheme.light, .dark] {
            for (hour, expected) in [(7, SjelBackdrop.morning), (12, .day), (17, .evening), (21, .night)] {
                #expect(SjelBackdrop.interpolatedColors(scheme, hour: hour, minute: 0, sunriseHour: 7, sunsetHour: 17) == expected.colors(scheme))
            }
            #expect(SjelBackdrop.interpolatedColors(scheme, hour: 0, minute: 0) == SjelBackdrop.interpolatedColors(scheme, hour: 24, minute: 0))
        }
    }

    @Test("Each hour has one backdrop")
    func hours() {
        #expect([0, 4, 5, 10, 11, 16, 17, 20, 21, 23].map(SjelBackdrop.init(hour:)) ==
            [.night, .night, .morning, .morning, .day, .day, .evening, .evening, .night, .night])
    }

    @Test("Interpolated backdrop stays readable across 48 half-hour samples", arguments: [ColorScheme.light, .dark])
    func interpolatedBackdrop(scheme: ColorScheme) throws {
        let text = Color.Resolved(red: scheme == .dark ? 1 : 0, green: scheme == .dark ? 1 : 0, blue: scheme == .dark ? 1 : 0)
        let tiles = [false, true].map { SjelBackdrop.tile(scheme, isOpen: $0) }
        let accent = try Self.accent(scheme)
        #expect(SjelBackdrop.interpolatedColors(scheme, hour: 5, minute: 0) == SjelBackdrop.morning.colors(scheme))
        #expect(SjelBackdrop.interpolatedColors(scheme, hour: 11, minute: 0) == SjelBackdrop.day.colors(scheme))
        #expect(SjelBackdrop.interpolatedColors(scheme, hour: 17, minute: 0) == SjelBackdrop.evening.colors(scheme))
        #expect(SjelBackdrop.interpolatedColors(scheme, hour: 21, minute: 0) == SjelBackdrop.night.colors(scheme))
        for step in 0..<48 {
            let hour = step / 2
            let minute = (step % 2) * 30
            let colors = SjelBackdrop.interpolatedColors(scheme, hour: hour, minute: minute)
            #expect(colors.count == 9)
            for color in colors {
                let onTiles = tiles.map { tile in
                    func over(_ top: Float, _ bottom: Float) -> Float { top * tile.opacity + bottom * (1 - tile.opacity) }
                    return Color.Resolved(red: over(tile.red, color.red), green: over(tile.green, color.green), blue: over(tile.blue, color.blue))
                }
                for surface in [color] + onTiles {
                    #expect(ratio(text, surface) >= 7)
                    #expect(ratio(SjelText.secondary.resolved(scheme, contrast: .standard), surface) >= 4.5)
                    #expect(ratio(accent, surface) >= 4.5)
                }
            }
        }
    }

    @Test("Motion values resolve cleanly with Reduce Motion")
    func motion() {
        #expect(SjelMotion.resolve(SjelMotion.open, reduceMotion: true) == SjelMotion.reduceFade)
        #expect(SjelMotion.resolve(SjelMotion.open, reduceMotion: false) == SjelMotion.open)
        #expect(SjelMotion.resolve(SjelMotion.state, reduceMotion: true) == SjelMotion.reduceFade)
        #expect(SjelMotion.resolve(SjelMotion.state, reduceMotion: false) == SjelMotion.state)
    }

    /// Reads the colour set that both apps compile.
    private static func accent(_ scheme: ColorScheme) throws -> Color.Resolved {
        struct ColorSet: Decodable {
            struct Entry: Decodable {
                struct Appearance: Decodable { let value: String }
                struct Value: Decodable { let components: [String: String] }
                let appearances: [Appearance]?
                let color: Value
            }
            let colors: [Entry]
        }
        let file = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Accent.xcassets/AccentColor.colorset/Contents.json")
        let set = try JSONDecoder().decode(ColorSet.self, from: Data(contentsOf: file))
        let entry = try #require(set.colors.first { ($0.appearances?.first?.value == "dark") == (scheme == .dark) })
        let hex = try ["red", "green", "blue"].map { name in
            try #require(entry.color.components[name].flatMap { UInt32($0.dropFirst(2), radix: 16) })
        }
        return Color.Resolved(hex: hex[0] << 16 | hex[1] << 8 | hex[2])
    }

    @Test("Surfaces follow the environment")
    func environment() {
        var values = EnvironmentValues()
        values.colorScheme = .dark
        #expect(SjelSurface.card.resolve(in: values) == SjelSurface.card.resolved(.dark, contrast: .standard))
        values.colorScheme = .light
        #expect(SjelSurface.card.resolve(in: values) == SjelSurface.card.resolved(.light, contrast: .standard))
    }
}
