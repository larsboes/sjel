import SoundscapeKit
import SwiftUI

extension Color {
    /// This color as text or a symbol on a light page: darker, with the same hue, until it has a contrast of 4.5:1.
    /// The colors of the sounds are made for dark pages, where they stay as they are.
    func readable(in scheme: ColorScheme) -> Color {
        guard scheme == .light else { return self }
        let color = resolve(in: EnvironmentValues())
        let factor = min(1, Self.readableLuminance / max(color.luminance, .leastNonzeroMagnitude))
        return Color(.sRGBLinear, red: Double(color.linearRed * factor), green: Double(color.linearGreen * factor),
                     blue: Double(color.linearBlue * factor), opacity: Double(color.opacity))
    }

    /// The tinted light pages of the player have a luminance of at least 0.8: (0.8 + 0.05) / 4.5 - 0.05.
    private static let readableLuminance: Float = 0.138
}

extension Color.Resolved {
    /// Relative luminance as in WCAG 2.
    var luminance: Float { 0.2126 * linearRed + 0.7152 * linearGreen + 0.0722 * linearBlue }
}
