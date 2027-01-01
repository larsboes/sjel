import SwiftUI

extension EnvironmentValues {
    /// The fill opacity of every `SjelCard`. The default is opaque. A window with a translucent
    /// background can lower it, but must set 1 for Reduce Transparency and Increase Contrast.
    @Entry public var sjelCardOpacity: Double = 1
    /// False draws `sjelGlass` as a plain card. For images of a view: `cacheDisplay` leaves out glass and all that shares its layer.
    @Entry public var sjelDrawsGlass = true
    /// Set by `sjelBackdrop(hour:minute:)`. A card on the backdrop looks like a tile.
    @Entry var isOnSjelBackdrop = false
}

/// The one content card for the Mac and iPhone apps: opaque by default, neutral and outlined.
/// Show a status on an icon or a `SjelStatusPill` inside the card, not on the card.
public struct SjelCard<Content: View>: View {
    let spacing: CGFloat
    let padding: CGFloat
    let content: Content

    public init(
        spacing: CGFloat = SjelSpacing.m,
        padding: CGFloat = SjelSpacing.l,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sjelCardSurface()
    }
}

/// The one surface of cards and tiles. A page on the backdrop shows both as tiles, and the translucent window of the Mac shows both as cards.
/// It stays one type: two modifiers that contain each other end in a stack overflow (`SurfaceTests`).
private struct SjelSurfaceModifier: ViewModifier {
    enum Kind { case card, tile(isOpen: Bool) }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.sjelCardOpacity) private var opacity
    @Environment(\.isOnSjelBackdrop) private var isOnBackdrop
    #if os(macOS)
    @Environment(\.appearsActive) private var isActive
    #else
    private var isActive: Bool { true }
    #endif
    let kind: Kind

    @ViewBuilder func body(content: Content) -> some View {
        switch kind {
        case .card where isOnBackdrop: tile(content, isOpen: false)
        case .tile(let isOpen) where isOnBackdrop || opacity == 1: tile(content, isOpen: isOpen)
        case .card, .tile: card(content)
        }
    }

    @ViewBuilder private func card(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous)
        if opacity < 1 {
            let dark = scheme == .dark
            content
                .background(SjelSurface.card.opacity(opacity), in: shape)
                .overlay(shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(dark ? (isActive ? 0.22 : 0.14) : (isActive ? 0.92 : 0.65)),
                                 .white.opacity(dark ? 0.05 : (isActive ? 0.30 : 0.18))],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: dark ? 0.75 : 1
                ))
                .containerShape(shape)
        } else {
            content
                .background(SjelSurface.card, in: shape)
                .overlay(shape.strokeBorder(SjelSurface.border, lineWidth: 1))
                .containerShape(shape)
        }
    }

    @ViewBuilder private func tile(_ content: Content, isOpen: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: SjelRadius.tile, style: .continuous)
        if reduceTransparency || contrast == .increased {
            content.background(SjelSurface.card, in: shape).overlay(shape.strokeBorder(SjelSurface.border, lineWidth: 1))
        } else {
            let dark = scheme == .dark
            content
                .background(Color(SjelBackdrop.tile(scheme, isOpen: isOpen)), in: shape)
                // Light from above draws the edge; avoid a live Gaussian shadow pass per tile during drag and scroll.
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.2 : 0.95), .white.opacity(dark ? 0.04 : 0.35)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: dark ? 0.75 : 1))
                .overlay { if !dark { shape.strokeBorder(.black.opacity(0.06), lineWidth: 0.5) } }
        }
    }
}

extension View {
    /// The fill and outline of `SjelCard`, for content that sets its own size and padding.
    public func sjelCardSurface() -> some View { modifier(SjelSurfaceModifier(kind: .card)) }
}

/// `SjelBackdrop` as a view. With Reduce Transparency, Increase Contrast, reduced resource usage, or `.off` mode it is the plain canvas.
public struct SjelBackdropView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.systemPrefersReducedResourceUsage) private var reducedResources
    let backdrop: SjelBackdrop
    let time: (hour: Int, minute: Int)?
    let mode: SjelBackdropMode
    let sunriseHour: Double
    let sunsetHour: Double

    public init(_ backdrop: SjelBackdrop) {
        self.backdrop = backdrop
        self.time = nil
        self.mode = .clock
        self.sunriseHour = 5
        self.sunsetHour = 17
    }

    public init(
        hour: Int,
        minute: Int,
        mode: SjelBackdropMode = .clock,
        sunriseHour: Double = 5,
        sunsetHour: Double = 17
    ) {
        self.backdrop = SjelBackdrop(hour: hour)
        self.time = (hour, minute)
        self.mode = mode
        self.sunriseHour = sunriseHour
        self.sunsetHour = sunsetHour
    }

    public var body: some View {
        ZStack {
            Rectangle().fill(SjelSurface.canvas)
            if mode != .off, !reduceTransparency, contrast != .increased, !reducedResources {
                let colors = if let time {
                    SjelBackdrop.interpolatedColors(
                        scheme,
                        hour: time.hour,
                        minute: time.minute,
                        sunriseHour: mode == .solar ? sunriseHour : 5,
                        sunsetHour: mode == .solar ? sunsetHour : 17
                    )
                } else {
                    backdrop.colors(scheme)
                }
                MeshGradient(width: 3, height: 3, points: [
                    [0, 0], [0.5, 0], [1, 0], [0, 0.4], [0.6, 0.34], [1, 0.46], [0, 1], [0.5, 1], [1, 1],
                ], colors: colors.map { Color($0) })
                    .drawingGroup()
                    .animation(reduceMotion ? nil : .smooth(duration: 2), value: backdrop)
            }
        }
        .ignoresSafeArea()
    }
}

private struct PageBackdrop: ViewModifier {
    @Environment(SjelPreferencesStore.self) private var preferences: SjelPreferencesStore?
    let hour: Int
    let minute: Int
    let date: Date

    func body(content: Content) -> some View {
        let mode = preferences?.value.backdropMode ?? .clock
        let solar = mode == .solar ? SjelBackdrop.solarHours(for: date) : nil
        content.environment(\.isOnSjelBackdrop, mode != .off)
            .background {
                SjelBackdropView(hour: hour, minute: minute, mode: mode,
                                 sunriseHour: solar?.sunrise ?? 5, sunsetHour: solar?.sunset ?? 17)
            }
    }
}

/// One day's summary sample for `SjelRhythmRibbon`.
public struct SjelRhythmSample: Identifiable, Sendable, Equatable {
    public let id: String
    /// Sleep duration normalized to 0...1 (e.g., `hours / targetHours`).
    public let sleep: Double?
    /// Mood valence normalized to 0...1.
    public let mood: Double?
    /// Focus minutes normalized to 0...1.
    public let focus: Double?

    public init(id: String, sleep: Double? = nil, mood: Double? = nil, focus: Double? = nil) {
        self.id = id
        self.sleep = sleep.map { min(max($0, 0), 1) }
        self.mood = mood.map { min(max($0, 0), 1) }
        self.focus = focus.map { min(max($0, 0), 1) }
    }
}

/// Compact generative Canvas strip weaving recent sleep, mood, and focus rhythm into one calm glance.
public struct SjelRhythmRibbon: View {
    @Environment(\.colorScheme) private var scheme
    let samples: [SjelRhythmSample]
    let accent: Color

    public init(samples: [SjelRhythmSample], accent: Color = .accentColor) {
        self.samples = samples
        self.accent = accent
    }

    public var body: some View {
        Canvas { context, size in
            guard !samples.isEmpty else { return }
            let count = samples.count
            let gap: CGFloat = 4
            let barWidth = max((size.width - gap * CGFloat(count - 1)) / CGFloat(count), 3)
            let isDark = scheme == .dark

            for (index, sample) in samples.enumerated() {
                let x = CGFloat(index) * (barWidth + gap)
                let trackRect = CGRect(x: x, y: 0, width: barWidth, height: size.height)
                context.fill(
                    Path(roundedRect: trackRect, cornerRadius: barWidth * 0.4),
                    with: .color((isDark ? Color.white : Color.black).opacity(isDark ? 0.08 : 0.06))
                )
                if let sleep = sample.sleep {
                    let h = max(size.height * CGFloat(sleep), 4)
                    let rect = CGRect(x: x, y: size.height - h, width: barWidth, height: h)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barWidth * 0.4),
                        with: .color(accent.opacity(isDark ? 0.55 : 0.45))
                    )
                }
                if let focus = sample.focus, focus > 0 {
                    let h = max(size.height * 0.25 * CGFloat(focus), 3)
                    let rect = CGRect(x: x, y: size.height - h, width: barWidth, height: h)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barWidth * 0.4),
                        with: .color(accent.opacity(0.95))
                    )
                }
                if let mood = sample.mood {
                    let dotRadius = min(barWidth * 0.35, 3.5)
                    let y = size.height * (1 - CGFloat(mood))
                    let clampedY = min(max(y, dotRadius + 1), size.height - dotRadius - 1)
                    let dotRect = CGRect(
                        x: x + barWidth * 0.5 - dotRadius,
                        y: clampedY - dotRadius,
                        width: dotRadius * 2,
                        height: dotRadius * 2
                    )
                    context.fill(Path(ellipseIn: dotRect), with: .color(.primary.opacity(0.85)))
                }
            }
        }
        .frame(height: 28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recent rhythm")
        .accessibilityValue("\(samples.count) days")
    }
}

/// Calm procedural wave visual for an active Soundscape session.
/// Stops animating when paused, under Reduce Motion, or when the system prefers reduced resource usage.
public struct SjelSoundscapePulse: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.systemPrefersReducedResourceUsage) private var reducedResources
    @Environment(\.scenePhase) private var scenePhase
    let isPlaying: Bool
    let accent: Color

    public init(isPlaying: Bool, accent: Color = .accentColor) {
        self.isPlaying = isPlaying
        self.accent = accent
    }

    public var body: some View {
        let shouldAnimate = isPlaying && scenePhase == .active && !reduceMotion && !reducedResources
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !shouldAnimate)) { context in
            let phase = shouldAnimate ? context.date.timeIntervalSinceReferenceDate * 0.9 : 0
            Canvas { ctx, size in
                let midY = size.height * 0.5
                let amplitude = isPlaying ? size.height * 0.28 : size.height * 0.08
                for layer in 0..<2 {
                    var path = Path()
                    let offset = Double(layer) * 1.1
                    let steps = 36
                    for i in 0...steps {
                        let t = Double(i) / Double(steps)
                        let x = size.width * CGFloat(t)
                        let envelope = sin(t * .pi)
                        let y = midY + CGFloat(sin(t * .pi * 2.5 + phase + offset) * envelope) * amplitude
                        if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                        else { path.addLine(to: CGPoint(x: x, y: y)) }
                    }
                    ctx.stroke(
                        path,
                        with: .color(accent.opacity(layer == 0 ? 0.75 : 0.35)),
                        style: StrokeStyle(lineWidth: layer == 0 ? 2 : 1.5, lineCap: .round)
                    )
                }
            }
        }
        .frame(height: 28)
        .accessibilityHidden(true)
    }
}

extension View {
    /// The page background of the iPhone app. Each `SjelCard` on it becomes a tile, so the page needs no other change.
    /// Pass `minute` to blend smoothly between adjacent palettes.
    public func sjelBackdrop(hour: Int, minute: Int = 0, date: Date = .now) -> some View {
        modifier(PageBackdrop(hour: hour, minute: minute, date: date))
    }

    /// `glassEffect`, unless `sjelDrawsGlass` is false.
    public func sjelGlass(_ glass: Glass = .regular, in shape: some Shape) -> some View { modifier(SjelGlass(glass: glass, shape: shape)) }

    /// A field over a list. The tint keeps the words behind the glass from mixing with the words in it.
    public func sjelBarGlass() -> some View { modifier(BarGlass()) }

    /// The surface of a tile that sits on `SjelBackdropView`. An open tile shows its content in place.
    public func sjelTileSurface(isOpen: Bool = false) -> some View { modifier(SjelSurfaceModifier(kind: .tile(isOpen: isOpen))) }
}

private struct SjelGlass<S: Shape>: ViewModifier {
    @Environment(\.sjelDrawsGlass) private var drawsGlass
    let glass: Glass
    let shape: S

    func body(content: Content) -> some View {
        if drawsGlass { content.glassEffect(glass, in: shape) } else { content.background(SjelSurface.card, in: shape) }
    }
}

private struct BarGlass: ViewModifier {
    @Environment(\.self) private var environment

    func body(content: Content) -> some View {
        content.sjelGlass(.regular.tint(Color(SjelSurface.card.resolve(in: environment)).opacity(0.72)).interactive(), in: .rect(cornerRadius: SjelRadius.tile, style: .continuous))
    }
}

/// A form or a plain list on the backdrop, with the rows of a tile. A row with its own background keeps it.
public struct SjelForm<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// The translucent window of the Mac has its own background, so there the rows are cards.
    @Environment(\.sjelCardOpacity) private var opacity
    let hour: Int
    let content: Content

    public init(hour: Int, @ViewBuilder content: () -> Content) {
        self.hour = hour
        self.content = content()
    }

    public var body: some View {
        let isPlain = reduceTransparency || contrast == .increased
        let isWindow = opacity < 1
        let form = Form {
            Group { content }.listRowBackground(isPlain ? AnyView(Rectangle().fill(SjelSurface.card)) : isWindow ? AnyView(Rectangle().fill(SjelSurface.card.opacity(opacity))) : AnyView(Color(SjelBackdrop.tile(scheme, isOpen: false))))
        }
        // On the Mac the default is columns without tiles.
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        if isWindow { form } else { form.sjelBackdrop(hour: hour) }
    }
}

/// A page of `SjelGroup`s on the backdrop.
public struct SjelGroupPage<Content: View>: View {
    let hour: Int
    let content: Content

    public init(hour: Int, @ViewBuilder content: () -> Content) {
        self.hour = hour
        self.content = content()
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SjelSpacing.l) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(SjelSpacing.l)
        }
        .sjelBackdrop(hour: hour)
    }
}

/// Related rows on one tile, with thin lines between them.
public struct SjelGroup<Content: View>: View {
    let title: String?
    let content: Content

    public init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            if let title {
                Text(title).font(.title3.weight(.semibold)).padding(.horizontal, SjelSpacing.xs).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider().opacity(0.6) }
                        row.padding(.vertical, 6)
                    }
                }
            }
            .padding(.horizontal, SjelSpacing.l)
            .padding(.vertical, 6)
            .sjelTileSurface()
        }
    }
}

/// One line of a `SjelGroup` that opens a page: symbol, title and a short value. The parts stack at accessibility sizes.
public struct SjelGroupRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let detail: String?
    let systemImage: String
    let value: String?

    public init(_ title: String, detail: String? = nil, systemImage: String, value: String? = nil) {
        (self.title, self.detail, self.systemImage, self.value) = (title, detail, systemImage, value)
    }

    public var body: some View {
        let stacks = typeSize.isAccessibilitySize
        let layout = stacks ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: SjelSpacing.m))
        layout {
            if !stacks { Image(systemName: systemImage).foregroundStyle(Color.accentColor).frame(width: 26).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                if let detail, !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(SjelText.secondary) }
            }
            if !stacks { Spacer(minLength: SjelSpacing.s) }
            if let value { Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(SjelText.secondary) }
            SjelChevron()
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// One line of a `SjelGroup` that opens nothing: an optional symbol, title, detail and a short value.
public struct SjelGroupLine: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let detail: String?
    let systemImage: String?
    let tint: Color
    let value: String?

    public init(_ title: String, detail: String? = nil, systemImage: String? = nil, tint: Color = .accentColor, value: String? = nil) {
        (self.title, self.detail, self.systemImage, self.tint, self.value) = (title, detail, systemImage, tint, value)
    }

    public var body: some View {
        HStack(spacing: SjelSpacing.m) {
            if let systemImage, !typeSize.isAccessibilitySize { Image(systemName: systemImage).foregroundStyle(tint).frame(width: 26).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                if let detail, !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(SjelText.secondary) }
            }
            Spacer(minLength: 0)
            if let value { Text(value).font(.subheadline.monospacedDigit()).foregroundStyle(SjelText.secondary) }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The mark of a card that opens in place.
public struct SjelFold: View {
    let isOpen: Bool

    public init(isOpen: Bool) { self.isOpen = isOpen }

    public var body: some View {
        Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(SjelText.secondary).accessibilityHidden(true)
    }
}

/// A tile that opens in place to reveal its details. No haptic fires on expand/collapse.
public struct SjelOpenCard<Header: View, Content: View>: View {
    let isOpen: Bool
    let accessibilityID: String?
    let toggle: () -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    public init(
        isOpen: Bool,
        accessibilityID: String? = nil,
        toggle: @escaping () -> Void,
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isOpen = isOpen
        self.accessibilityID = accessibilityID
        self.toggle = toggle
        self.header = header
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: SjelSpacing.s) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: SjelSpacing.s) {
                    header()
                    Spacer(minLength: 0)
                    if isOpen { SjelFold(isOpen: true) }
                }
                .multilineTextAlignment(.leading)
                .padding([.horizontal, .top], SjelSpacing.l)
                .padding(.bottom, isOpen ? 0 : SjelSpacing.l)
                .frame(maxWidth: .infinity, maxHeight: isOpen ? nil : .infinity, alignment: .topLeading)
                .contentShape(.rect(cornerRadius: SjelRadius.tile))
            }
            .buttonStyle(SjelPress())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(isOpen ? "Open" : "Closed")
            .accessibilityIdentifier(accessibilityID ?? "")
            if isOpen {
                VStack(alignment: .leading, spacing: SjelSpacing.xs) { content() }
                    .padding(.horizontal, SjelSpacing.l)
                    .padding(.bottom, SjelSpacing.s)
                    .transition(.opacity)
            }
        }
        .sjelTileSurface(isOpen: isOpen)
    }
}

/// A tile gives way under the finger. With Reduce Motion it only dims.
public struct SjelPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: configuration.isPressed)
    }
}

/// Compact status pill for counts, states and badges. The text keeps full contrast, so only the icon
/// carries the colour. A coloured pill without an icon shows a dot.
public struct SjelStatusPill: View {
    public let text: String
    public var systemImage: String? = nil
    public var tint: Color = .secondary

    public init(text: String, systemImage: String? = nil, tint: Color = .secondary) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    public var body: some View {
        HStack(spacing: SjelSpacing.xs) {
            if let systemImage {
                Image(systemName: systemImage).foregroundStyle(tint)
            } else if tint != .secondary {
                Image(systemName: "circle.fill").imageScale(.small).foregroundStyle(tint)
            }
            Text(text).foregroundStyle(.primary)
        }
        .font(.footnote.weight(.semibold).monospacedDigit())
        .padding(.horizontal, SjelSpacing.s)
        .padding(.vertical, 3)
        .background(SjelSurface.inset, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
    }
}

/// A choice in a row of choices, as Liquid Glass: a filter with a count, or a sound with its symbol.
/// Put the chips of one row in a `GlassEffectContainer`. Do not put them on glass.
public struct SjelChip: View {
    public enum Size: Sendable { case regular, compact }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let systemImage: String?
    let count: String?
    let tint: Color
    let size: Size
    let isSelected: Bool
    let action: () -> Void

    /// Leave `count` nil while it loads or when the choice has none.
    public init(_ title: String, systemImage: String? = nil, count: String? = nil, tint: Color = .accentColor,
                size: Size = .regular, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.count = count
        self.tint = tint
        self.size = size
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        let compact = size == .compact
        Button {
            withAnimation(reduceMotion ? nil : .snappy) { action() }
        } label: {
            HStack(spacing: SjelSpacing.xs) {
                if let systemImage { Image(systemName: systemImage).imageScale(.small).accessibilityHidden(true) }
                Text(title).lineLimit(1)
                if let count {
                    Text(count).fontWeight(.semibold).monospacedDigit()
                        .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(SjelText.secondary))
                }
            }
            .font((compact ? Font.footnote : .callout).weight(isSelected ? .semibold : .regular))
            .fixedSize()
            .padding(.horizontal, compact ? SjelSpacing.s : SjelSpacing.m)
            .padding(.vertical, compact ? SjelSpacing.xs : 6)
            .contentShape(.capsule)
            .sjelGlass(isSelected ? .regular.tint(tint.opacity(0.34)).interactive() : .regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One line of a card or list: icon, title, detail and a trailing control. The parts stack at accessibility sizes.
public struct SjelRow<Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .headline) private var iconSize: CGFloat = 36
    let title: String
    let detail: String?
    let systemImage: String
    let tint: Color
    let trailing: Trailing

    public init(
        _ title: String,
        detail: String? = nil,
        systemImage: String,
        tint: Color = .accentColor,
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.tint = tint
        self.trailing = trailing()
    }

    public var body: some View {
        let stacks = typeSize.isAccessibilitySize
        let layout = stacks
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: SjelSpacing.s))
            : AnyLayout(HStackLayout(spacing: SjelSpacing.m))
        layout {
            Image(systemName: systemImage)
                .font(.headline)
                .foregroundStyle(tint)
                .frame(width: iconSize, height: iconSize)
                .background(SjelSurface.inset, in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(SjelText.secondary)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            if !stacks { Spacer(minLength: 0) }
            trailing
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

/// The trailing mark of a `SjelRow` that opens a page. Hidden at accessibility sizes, where it would take its own line.
public struct SjelChevron: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    public init() {}

    public var body: some View {
        if !typeSize.isAccessibilitySize {
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
    }
}

/// The one prominent button of a screen on the iPhone. The system keeps its label white, which is unreadable on
/// the light accent of dark mode. The Mac needs no style of its own, because AppKit picks a readable label.
public struct SjelProminentButtonStyle: PrimitiveButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View { Prominent(configuration: configuration) }

    private struct Prominent: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration

        var body: some View {
            Button(role: configuration.role, action: configuration.trigger) {
                if isEnabled {
                    configuration.label.foregroundStyle(SjelText.onAccent)
                } else {
                    configuration.label
                }
            }
            .buttonStyle(.glassProminent)
        }
    }
}

public extension PrimitiveButtonStyle where Self == SjelProminentButtonStyle {
    static var sjelProminent: SjelProminentButtonStyle { SjelProminentButtonStyle() }
}

/// Side-by-side `from → to` range pill for version bumps, time spans, or calendar moves.
public struct SjelRangePill: View {
    public let from: String
    public let to: String
    public var accent: Color = .accentColor

    public init(from: String, to: String, accent: Color = .accentColor) {
        self.from = from
        self.to = to
        self.accent = accent
    }

    public var body: some View {
        HStack(spacing: 4) {
            Text(from)
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: SjelRadius.chip))
            Image(systemName: "arrow.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(to)
                .font(.caption.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: SjelRadius.chip))
                .foregroundStyle(accent)
        }
    }
}

/// "1 match", "2 matches". Foundation's grammar agreement, so the UI never shows "match(es)".
/// Foundation misreads a noun that starts with a verb-like word ("1 scanned targets",
/// "2 update commit", "4 commit"). Use a plain noun there, for example "target" or "update", and check
/// a new noun with both 1 and 2.
public func sjelCount(_ count: Int, _ noun: String) -> String {
    String(AttributedString(localized: "^[\(count) \(noun)](inflect: true)").characters)
}
