import SwiftUI

/// Opaque fills for the content layer. Glass stays on navigation and controls.
/// Each value resolves from the view's appearance and contrast setting.
public enum SjelSurface: ShapeStyle, CaseIterable, Sendable {
    /// The page behind the cards.
    case canvas
    /// `SjelCard`.
    case card
    /// A quiet area inside a card, for example an icon circle.
    case inset
    /// The card outline. With increased contrast it reaches 3:1 against the card.
    case border

    public func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        resolved(environment.colorScheme, contrast: environment.colorSchemeContrast)
    }

    func resolved(_ scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color.Resolved {
        let increased = contrast == .increased
        return switch (self, scheme == .dark) {
        case (.canvas, false): Color.Resolved(hex: increased ? 0xEAEAEE : 0xF5F5F7)
        case (.canvas, true): Color.Resolved(hex: increased ? 0x0E0E10 : 0x1A1A1C)
        case (.card, false): Color.Resolved(hex: 0xFFFFFF)
        case (.card, true): Color.Resolved(hex: increased ? 0x1C1C1F : 0x28282B)
        case (.inset, false): Color.Resolved(hex: increased ? 0xE2E2E8 : 0xF0F0F3)
        case (.inset, true): Color.Resolved(hex: increased ? 0x303035 : 0x38383C)
        case (.border, false): Color.Resolved(hex: increased ? 0x7A7A80 : 0xE3E3E7)
        case (.border, true): Color.Resolved(hex: increased ? 0x8E8E94 : 0x3A3A3E)
        }
    }
}

/// Text colours that reach 4.5:1 where the system's own do not.
public enum SjelText: ShapeStyle, CaseIterable, Sendable {
    /// Supporting text on `SjelSurface`. System secondary stays below 4.5:1 on a white card.
    case secondary
    /// A label on a fill in the accent colour. The dark accent is light, so its label is dark.
    case onAccent

    public func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        resolved(environment.colorScheme, contrast: environment.colorSchemeContrast)
    }

    func resolved(_ scheme: ColorScheme, contrast: ColorSchemeContrast) -> Color.Resolved {
        let increased = contrast == .increased
        return switch (self, scheme == .dark) {
        case (.secondary, false): Color.Resolved(hex: increased ? 0x3C3C3C : 0x5E5E5E)
        case (.secondary, true): Color.Resolved(hex: increased ? 0xD6D6D6 : 0xB3B3B3)
        case (.onAccent, false): Color.Resolved(hex: 0xFFFFFF)
        case (.onAccent, true): Color.Resolved(hex: 0x10282A)
        }
    }
}

extension Color.Resolved {
    init(hex: UInt32) {
        self.init(red: Float(hex >> 16 & 0xFF) / 255, green: Float(hex >> 8 & 0xFF) / 255, blue: Float(hex & 0xFF) / 255)
    }
}

/// The page behind the iPhone's Today: soft colour that follows the time of day, strongest at the top.
/// Text and glass controls can sit on it directly. `SjelTokenTests` checks the contrast on every colour of it.
public enum SjelBackdrop: CaseIterable, Sendable {
    case morning, day, evening, night

    public init(hour: Int) {
        self = switch hour {
        case 5..<11: .morning
        case 11..<17: .day
        case 17..<21: .evening
        default: .night
        }
    }

    /// Three rows of three colours, from the top left.
    func colors(_ scheme: ColorScheme) -> [Color.Resolved] {
        let hex: [UInt32] = switch (self, scheme == .dark) {
        case (.morning, false): [0xFFDBB9, 0xFFE0C2, 0xBEE9E4, 0xFFE2CC, 0xF4EDE0, 0xBCE9E6, 0xF6E9DE, 0xE6F0EC, 0xD0ECEA]
        case (.day, false): [0xBFE8EB, 0xBDEAE6, 0xCAE4F7, 0xC2EAEB, 0xDCF1EF, 0xCCE4F8, 0xDDF0F1, 0xE4F0F3, 0xD6E8F6]
        case (.evening, false): [0xFFD9C7, 0xF6D9E3, 0xE4DEF4, 0xFFD9C8, 0xF3DDEA, 0xD9E1F5, 0xF8E6DF, 0xF0E6F0, 0xDFE8F4]
        case (.night, false): [0xD8E0F5, 0xDFE0F4, 0xC8E6E8, 0xDAE0F6, 0xDCE0F5, 0xC6E7EA, 0xE0E5F7, 0xE4E7F5, 0xD8ECEF]
        case (.morning, true): [0x492E34, 0x2E344F, 0x0D3C40, 0x3B2830, 0x1E2C38, 0x123B3D, 0x17161C, 0x121A20, 0x0E2021]
        case (.day, true): [0x0B3C45, 0x103A47, 0x12375C, 0x123A44, 0x173239, 0x16334F, 0x0E1D21, 0x0F1A1F, 0x101D28]
        case (.evening, true): [0x522A2A, 0x4A2A4E, 0x253362, 0x43262C, 0x34263E, 0x1E2E48, 0x1D171B, 0x19171F, 0x121A24]
        case (.night, true): [0x1C2A6A, 0x2C2A64, 0x0A3B44, 0x1B2146, 0x20243A, 0x12363F, 0x10142A, 0x11151F, 0x0D1B21]
        }
        return hex.map(Color.Resolved.init(hex:))
    }

    /// The three-by-three palette blended smoothly between adjacent times of day.
    /// Each period holds its own colours across its window and blends linearly across the span to the next.
    public static func interpolatedColors(_ scheme: ColorScheme, hour: Int, minute: Int) -> [Color.Resolved] {
        let h = ((hour % 24) + 24) % 24
        let m = min(max(minute, 0), 59)
        let totalMinutes = Double(h * 60 + m)
        let stops: [(backdrop: SjelBackdrop, start: Double, end: Double)] = [
            (.morning, 5 * 60, 11 * 60),
            (.day, 11 * 60, 17 * 60),
            (.evening, 17 * 60, 21 * 60),
        ]
        let (from, to, fraction): (SjelBackdrop, SjelBackdrop, Float)
        if let idx = stops.firstIndex(where: { totalMinutes >= $0.start && totalMinutes < $0.end }) {
            let current = stops[idx]
            let next = idx + 1 < stops.count ? stops[idx + 1].backdrop : .night
            from = current.backdrop
            to = next
            fraction = Float((totalMinutes - current.start) / (current.end - current.start))
        } else {
            let nightStart: Double = 21 * 60
            let nightDuration: Double = 8 * 60
            let elapsed = totalMinutes >= nightStart ? totalMinutes - nightStart : totalMinutes + 3 * 60
            from = .night
            to = .morning
            fraction = Float(elapsed / nightDuration)
        }
        let a = from.colors(scheme)
        if fraction == 0 { return a }
        let b = to.colors(scheme)
        return zip(a, b).map { lhs, rhs in
            Color.Resolved(
                red: lhs.red + (rhs.red - lhs.red) * fraction,
                green: lhs.green + (rhs.green - lhs.green) * fraction,
                blue: lhs.blue + (rhs.blue - lhs.blue) * fraction,
                opacity: lhs.opacity + (rhs.opacity - lhs.opacity) * fraction
            )
        }
    }

    /// The fill of a tile on the backdrop. The colour behind it stays visible, so the tile has depth without a second glass layer.
    /// The open tile is whiter in light mode and deeper in dark mode, so its text gains contrast in both.
    static func tile(_ scheme: ColorScheme, isOpen: Bool = false) -> Color.Resolved {
        switch (scheme == .dark, isOpen) {
        case (false, false): Color.Resolved(red: 1, green: 1, blue: 1, opacity: 0.74)
        case (false, true): Color.Resolved(red: 1, green: 1, blue: 1, opacity: 0.88)
        case (true, false): Color.Resolved(red: 1, green: 1, blue: 1, opacity: 0.08)
        case (true, true): Color.Resolved(red: 0.02, green: 0.04, blue: 0.06, opacity: 0.36)
        }
    }
}

/// The spacing steps, in points.
public enum SjelSpacing {
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
}

/// The corner radii, in points.
public enum SjelRadius {
    public static let card: CGFloat = 16
    /// A tile on `SjelBackdrop`.
    public static let tile: CGFloat = 22
    /// A shape inside a card.
    public static let inset: CGFloat = 10
}

/// The three shared motion curves for Sjel.
/// Keep animations brief, interruptible, and limited to cards opening, controls changing state, and zoom transitions.
public enum SjelMotion {
    /// A card opens in place and its sibling closes.
    public static let open = Animation.smooth(duration: 0.35)
    /// Play, done, saved, or a numeric value changes.
    public static let state = Animation.snappy(duration: 0.25)
    /// Fade replacement when Reduce Motion is enabled.
    public static let reduceFade = Animation.easeOut(duration: 0.15)

    /// Returns `animation`, or `reduceFade` when Reduce Motion is enabled.
    public static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reduceFade : animation
    }
}
