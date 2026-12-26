import SjelKit
import SwiftUI

/// The subjects of Today below the first card, always in this order. Trips and events share the calendar.
enum TodayArea: String, CaseIterable, Identifiable {
    case calendar, homelab, tasks, me, inbox
    var id: Self { self }
}

/// One subject: its name and one short value. A tap opens its few items in place.
struct TodayTile<Items: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let symbol: String
    let value: String
    var isKnown = true
    /// Something needs the owner.
    var warns = false
    let isOpen: Bool
    let id: String
    let toggle: () -> Void
    @ViewBuilder let items: Items

    var body: some View {
        SjelOpenCard(isOpen: isOpen, accessibilityID: id, toggle: toggle) {
            VStack(alignment: .leading, spacing: 3) {
                TodayCaption(title: title, symbol: symbol)
                HStack(spacing: 5) {
                    if warns { Image(systemName: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange).accessibilityLabel("Needs you") }
                    Text(value)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(isKnown ? AnyShapeStyle(.primary) : AnyShapeStyle(SjelText.secondary))
                        .contentTransition(.numericText())
                        .lineLimit(isOpen || typeSize.isAccessibilitySize ? 4 : 2)
                }
            }
        } content: {
            items
        }
    }
}

struct TodayCaption: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(Color.accentColor).accessibilityHidden(true)
            Text(title).foregroundStyle(SjelText.secondary)
        }
        .font(.subheadline.weight(.semibold))
    }
}

/// A line inside an open tile. With an action it is a button.
struct TodayItem: View {
    let title: String
    var detail: String?
    var warning: String?
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { label }.buttonStyle(SjelPress())
        } else {
            label.accessibilityElement(children: .combine)
        }
    }

    private var label: some View {
        HStack(spacing: SjelSpacing.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                if let warning { Label(warning, systemImage: "exclamationmark.circle.fill").labelStyle(TodayWarningStyle()) }
                if let detail, !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(SjelText.secondary) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if action != nil { SjelChevron() }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
    }
}

/// The last line of an open tile: the way to the full page.
struct TodayMore: View {
    let title: String
    let id: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Color.accentColor)
                Spacer(minLength: 0)
                SjelChevron()
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(SjelPress())
        .accessibilityIdentifier(id)
    }
}

/// The colour stays on the icon, so the words keep full contrast.
struct TodayWarningStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.foregroundStyle(.orange).imageScale(.small)
            configuration.title.foregroundStyle(.primary)
        }
        .font(.subheadline.weight(.medium))
    }
}

/// Two half tiles of one height. They stack at accessibility sizes, and while one of them is open.
struct TodayPair<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let isOpen: Bool
    @ViewBuilder let content: Content

    var body: some View {
        let layout = isOpen || typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: SjelSpacing.m)) : AnyLayout(HStackLayout(alignment: .top, spacing: SjelSpacing.m))
        layout { content }.fixedSize(horizontal: false, vertical: true)
    }
}

/// One event: its time, a rail that fills while it runs, and its title.
struct TodayEventRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let event: TodayFeed.Event
    let now: Date

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: SjelSpacing.m))
        layout {
            Text(when)
                .font(.subheadline.weight(isNow ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(isNow ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(SjelText.secondary))
                .frame(minWidth: typeSize.isAccessibilitySize ? nil : 52, alignment: .leading)
            Text(event.title).font(.body.weight(.medium)).lineLimit(2)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if isNow {
                Text("until \(event.end.formatted(date: .omitted, time: .shortened))")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(SjelText.secondary).lineLimit(1).layoutPriority(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var isNow: Bool { !event.allDay && event.start <= now }
    private var when: String { event.allDay ? "All day" : isNow ? "Now" : event.start.formatted(date: .omitted, time: .shortened) }
}

/// A booked journey among the events.
struct TodayDayRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let when: String
    let title: String
    let symbol: String

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: SjelSpacing.m))
        layout {
            Text(when).font(.subheadline.monospacedDigit()).foregroundStyle(SjelText.secondary).frame(minWidth: 52, alignment: .leading)
            Text(title).font(.body.weight(.medium)).foregroundStyle(.primary).multilineTextAlignment(.leading)
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
                Image(systemName: symbol).font(.subheadline).foregroundStyle(Color.accentColor).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// The nights of the last week as bars. The line is the night that Sjel plans for.
struct TodayNights: View {
    /// The oldest first.
    let hours: [Double]

    var body: some View {
        let need = MomentComposer.sleepNeedHours, top = max(hours.max() ?? 0, need) + 0.5
        GeometryReader { proxy in
            ZStack(alignment: .bottomLeading) {
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(hours.enumerated()), id: \.offset) { index, value in
                        Capsule()
                            .fill(Color.accentColor.opacity(index == hours.count - 1 ? 1 : 0.4))
                            .frame(width: 7, height: max(7, proxy.size.height * value / top))
                    }
                }
                Rectangle().fill(SjelText.secondary.opacity(0.5)).frame(height: 1).offset(y: -proxy.size.height * need / top)
            }
        }
        .frame(width: CGFloat(hours.count) * 11 - 4, height: 30)
        .accessibilityHidden(true)
    }
}
