import SwiftUI

/// How translucent Mac cards draw their edge.
/// `.gradient` avoids `.glassEffect(.clear)` inside the content layer.
public enum SjelCardEdge: Sendable {
    case clearGlass
    case gradient
}

extension EnvironmentValues {
    /// The fill opacity of every `SjelCard`. The default is opaque. A window with a translucent
    /// background can lower it, but must set 1 for Reduce Transparency and Increase Contrast.
    @Entry public var sjelCardOpacity: Double = 1
    /// The edge style used for translucent cards on the Mac window.
    @Entry public var sjelCardEdge: SjelCardEdge = .gradient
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
    @Environment(\.sjelCardEdge) private var cardEdge
    @Environment(\.isOnSjelBackdrop) private var isOnBackdrop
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
        if opacity < 1, cardEdge == .gradient {
            let dark = scheme == .dark
            content
                .background(SjelSurface.card.opacity(opacity), in: shape)
                .overlay(shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(dark ? 0.22 : 0.92), .white.opacity(dark ? 0.05 : 0.30)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: dark ? 0.75 : 1
                ))
        } else {
            content
                .background(SjelSurface.card.opacity(opacity), in: shape)
                .overlay(shape.strokeBorder(opacity < 1 ? AnyShapeStyle(.clear) : AnyShapeStyle(SjelSurface.border), lineWidth: 1))
                // On a translucent window, clear glass draws the edge.
                .glassEffect(opacity < 1 ? .clear : .identity, in: shape)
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
                // Light from above draws the edge.
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(dark ? 0.2 : 0.95), .white.opacity(dark ? 0.04 : 0.35)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: dark ? 0.75 : 1))
                .background(shape.fill(.black.opacity(dark ? 0 : 0.001)).shadow(color: .black.opacity(dark ? 0 : 0.07), radius: 14, y: 6))
        }
    }
}

extension View {
    /// The fill and outline of `SjelCard`, for content that sets its own size and padding.
    public func sjelCardSurface() -> some View { modifier(SjelSurfaceModifier(kind: .card)) }
}

/// `SjelBackdrop` as a view. With Reduce Transparency or Increase Contrast it is the plain canvas.
public struct SjelBackdropView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let backdrop: SjelBackdrop
    let time: (hour: Int, minute: Int)?

    public init(_ backdrop: SjelBackdrop) {
        self.backdrop = backdrop
        self.time = nil
    }

    public init(hour: Int, minute: Int) {
        self.backdrop = SjelBackdrop(hour: hour)
        self.time = (hour, minute)
    }

    public var body: some View {
        ZStack {
            Rectangle().fill(SjelSurface.canvas)
            if !reduceTransparency, contrast != .increased {
                let colors = if let time {
                    SjelBackdrop.interpolatedColors(scheme, hour: time.hour, minute: time.minute)
                } else {
                    backdrop.colors(scheme)
                }
                MeshGradient(width: 3, height: 3, points: [
                    [0, 0], [0.5, 0], [1, 0], [0, 0.4], [0.6, 0.34], [1, 0.46], [0, 1], [0.5, 1], [1, 1],
                ], colors: colors.map { Color($0) })
                    .animation(reduceMotion ? nil : .smooth(duration: 2), value: backdrop)
            }
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// The page background of the iPhone app. Each `SjelCard` on it becomes a tile, so the page needs no other change.
    /// Pass `minute` to blend smoothly between adjacent palettes.
    public func sjelBackdrop(hour: Int, minute: Int = 0) -> some View {
        environment(\.isOnSjelBackdrop, true).background { SjelBackdropView(hour: hour, minute: minute) }
    }

    /// The surface of a tile that sits on `SjelBackdropView`. An open tile shows its content in place.
    public func sjelTileSurface(isOpen: Bool = false) -> some View { modifier(SjelSurfaceModifier(kind: .tile(isOpen: isOpen))) }
}

/// A form or a plain list on the backdrop, with the rows of a tile. A row with its own background keeps it.
public struct SjelForm<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let hour: Int
    let content: Content

    public init(hour: Int, @ViewBuilder content: () -> Content) {
        self.hour = hour
        self.content = content()
    }

    public var body: some View {
        let isPlain = reduceTransparency || contrast == .increased
        Form {
            Group { content }.listRowBackground(isPlain ? AnyView(Rectangle().fill(SjelSurface.card)) : AnyView(Color(SjelBackdrop.tile(scheme, isOpen: false))))
        }
        .scrollContentBackground(.hidden)
        .sjelBackdrop(hour: hour)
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
            .glassEffect(isSelected ? .regular.tint(tint.opacity(0.34)).interactive() : .regular.interactive(), in: .capsule)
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
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            Image(systemName: "arrow.right")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(to)
                .font(.caption.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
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
