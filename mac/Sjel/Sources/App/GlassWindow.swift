import AppKit
import SjelKit
import SwiftUI

/// How much of the desktop shows through the window. The owner sets it in Settings → Appearance.
enum WindowGlass: String, CaseIterable, Identifiable {
    case solid, subtle, medium, clear

    static let storageKey = "sjel.appearance.windowGlass"
    static let standard = WindowGlass.subtle

    var id: Self { self }
    var title: String { rawValue.capitalized }

    @ViewBuilder fileprivate var background: some View {
        switch self {
        case .solid: Rectangle().fill(SjelSurface.canvas)
        case .subtle: Rectangle().fill(.thickMaterial)
        case .medium: Rectangle().fill(.regularMaterial)
        case .clear: DesktopBlur()
        }
    }

    /// How strong the colours of the time of day lie on the glass. A solid window stays plain.
    fileprivate var tint: Double {
        switch self {
        case .solid: 0
        case .subtle: 0.45
        case .medium: 0.35
        case .clear: 0.25
        }
    }
}

/// The colours of the iPhone's backdrop as a thin film on the window, so that the glass above has something behind it.
private struct WindowTint: View {
    @Environment(SjelPreferencesStore.self) private var preferences: SjelPreferencesStore?
    let strength: Double

    var body: some View {
        let mode = preferences?.value.backdropMode ?? .clock
        if strength > 0, mode != .off {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let components = Calendar.current.dateComponents([.hour, .minute], from: context.date)
                let solar = mode == .solar ? SjelBackdrop.solarHours(for: context.date) : nil
                WindowTintGradient(
                    hour: components.hour ?? 12,
                    minute: components.minute ?? 0,
                    mode: mode,
                    sunriseHour: solar?.sunrise ?? 5,
                    sunsetHour: solar?.sunset ?? 17
                )
                .opacity(strength)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Lightweight 3-stop gradient derived from `SjelBackdrop` so dragging or resizing the window avoids full-window mesh tessellation.
private struct WindowTintGradient: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.systemPrefersReducedResourceUsage) private var reducedResources
    let hour: Int
    let minute: Int
    let mode: SjelBackdropMode
    let sunriseHour: Double
    let sunsetHour: Double

    var body: some View {
        if mode != .off, !reduceTransparency, contrast != .increased, !reducedResources {
            let colors = SjelBackdrop.interpolatedColors(
                scheme,
                hour: hour,
                minute: minute,
                sunriseHour: mode == .solar ? sunriseHour : 5,
                sunsetHour: mode == .solar ? sunsetHour : 17
            )
            LinearGradient(
                colors: [Color(colors[0]), Color(colors[4]), Color(colors[8])],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        }
    }
}

/// The desktop, blurred. Follows the window's active state so unfocused windows stop re-blurring behind them.
private struct DesktopBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// How much colour fills the cards. 0 is clear glass and 1 is solid.
enum CardOpacity {
    static let storageKey = "sjel.appearance.cardFill"
    static let standard = 0.2

    /// Dark text on clear glass is hard to read over a dark wallpaper, so light mode keeps some fill.
    static func range(for scheme: ColorScheme) -> ClosedRange<Double> { scheme == .dark ? 0...1 : 0.5...1 }

    /// The fill to draw. Cards on a solid window are solid.
    static func resolved(_ stored: Double, on window: WindowGlass, scheme: ColorScheme) -> Double {
        let range = range(for: scheme)
        return window == .solid ? 1 : min(max(stored, range.lowerBound), range.upperBound)
    }
}

/// Keeps Sjel dark while the rest of the Mac follows the system.
enum DarkGlass {
    static let storageKey = "sjel.appearance.alwaysDark"
}

/// The window behind the content: system material that lets the desktop show softly through, with the colours of the time of day.
/// With Reduce Transparency or Increase Contrast, the window and its cards are solid.
private struct GlassWindow: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @AppStorage(DarkGlass.storageKey) private var alwaysDark = false
    @AppStorage(WindowGlass.storageKey) private var glass = WindowGlass.standard
    @AppStorage(CardOpacity.storageKey) private var cardOpacity = CardOpacity.standard

    func body(content: Content) -> some View {
        let window = reduceTransparency || contrast == .increased ? .solid : glass
        content
            // Lists and forms show the window instead of their own fill.
            .scrollContentBackground(.hidden)
            .environment(\.sjelCardOpacity, CardOpacity.resolved(cardOpacity, on: window, scheme: scheme))
            .containerBackground(for: .window) {
                ZStack {
                    window.background
                    WindowTint(strength: window.tint)
                }
            }
            .onChange(of: alwaysDark, initial: true) { NSApp.appearance = alwaysDark ? NSAppearance(named: .darkAqua) : nil }
    }
}

extension View {
    /// Apply once per window, to its root view.
    func glassWindow() -> some View { modifier(GlassWindow()).sjelAccent() }

    /// Makes `Color.accentColor` the accent of Sjel. SwiftUI on macOS 27 gives the system blue, although the app names its
    /// accent asset. `tint` would fill plain buttons. An accent chosen in System Settings stays.
    func sjelAccent() -> some View { modifier(WindowAccent()) }
}

private struct WindowAccent: ViewModifier {
    @Environment(SjelPreferencesStore.self) private var preferences: SjelPreferencesStore?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let preset = preferences?.value.accentPreset ?? .teal
        let accent = preset == .teal ? Color("AccentColor") : preset.color(for: scheme)
        return content.accentColor(UserDefaults.standard.object(forKey: "AppleAccentColor") == nil ? accent : nil)
    }
}
