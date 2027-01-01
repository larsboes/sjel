#if canImport(WidgetKit)
import SwiftUI
import WidgetKit

// MARK: - Shared Widget Background

/// Adaptive widget backdrop that respects Liquid Glass / Clear / Tinted rendering modes
/// while giving full-color widgets a crisp, subtle depth.
public struct SjelWidgetBackdrop: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var colorScheme
    public let accent: Color

    public init(accent: Color) {
        self.accent = accent
    }

    public var body: some View {
        if renderingMode != .fullColor {
            Color.clear
        } else if colorScheme == .dark {
            ZStack {
                Color(red: 0.05, green: 0.06, blue: 0.09)
                RadialGradient(
                    colors: [accent.opacity(0.24), accent.opacity(0.06), .clear],
                    center: .topLeading,
                    startRadius: 8,
                    endRadius: 240
                )
            }
        } else {
            ZStack {
                Color(red: 0.96, green: 0.97, blue: 0.99)
                RadialGradient(
                    colors: [accent.opacity(0.14), accent.opacity(0.03), .clear],
                    center: .topLeading,
                    startRadius: 8,
                    endRadius: 240
                )
            }
        }
    }
}

// MARK: - Today / Now Overview Widget View

public struct SjelTodayWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    public let snapshot: SjelTodaySnapshot
    public let date: Date

    public init(snapshot: SjelTodaySnapshot, date: Date = Date()) {
        self.snapshot = snapshot
        self.date = date
    }

    private var lead: SjelTodaySnapshot.Item? {
        snapshot.items.first
    }

    private var accent: Color {
        snapshot.decisionsUrgent ? .orange : .indigo
    }

    private var isAccessory: Bool {
        #if os(iOS)
        return family == .accessoryRectangular || family == .accessoryInline || family == .accessoryCircular
        #else
        return false
        #endif
    }

    private var defaultURL: URL? {
        if let raw = lead?.routeURL, let url = URL(string: raw) { return url }
        #if os(macOS)
        return SjelRoute.today.url
        #else
        return SjelRoute.soundscape.url
        #endif
    }

    public var body: some View {
        Group {
            #if os(iOS)
            switch family {
            case .accessoryInline:
                inlineView
            case .accessoryRectangular:
                accessoryRectangularView
            case .systemSmall:
                smallView
            case .systemMedium:
                mediumView
            default:
                largeView
            }
            #else
            switch family {
            case .systemSmall:
                smallView
            case .systemMedium:
                mediumView
            default:
                largeView
            }
            #endif
        }
        .widgetURL(defaultURL)
        .containerBackground(for: .widget) {
            if isAccessory {
                Color.clear
            } else {
                SjelWidgetBackdrop(accent: accent)
            }
        }
    }

    private var inlineView: some View {
        Label(lead?.title ?? "Sjel · All clear", systemImage: lead?.symbol ?? "checkmark.circle")
    }

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(lead?.isLead == true ? "NOW" : "SJEL", systemImage: lead?.symbol ?? "sparkles")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            Text(lead?.title ?? "All clear for now")
                .font(.headline)
                .lineLimit(1)
            if let detail = lead?.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: lead?.symbol ?? "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                    .widgetAccentable()
                Text(lead?.isLead == true ? "NOW" : "TODAY")
                    .font(.caption2.weight(.bold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                if snapshot.decisionsCount > 0 {
                    Text("\(snapshot.decisionsCount)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.20), in: Capsule())
                        .foregroundStyle(accent)
                        .widgetAccentable()
                }
            }

            if let lead {
                Text(lead.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                if let detail = lead.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } else {
                Text("All clear")
                    .font(.headline)
                Text("No urgent items right now")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                if snapshot.openTasksCount > 0 {
                    Label("\(snapshot.openTasksCount)", systemImage: "checklist")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(snapshot.overdueTasksCount > 0 ? .orange : .secondary)
                }
                if let nextEventTime = snapshot.nextEventTime, nextEventTime > date {
                    Label(nextEventTime.formatted(date: .omitted, time: .shortened), systemImage: "calendar")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 6) {
                    if snapshot.decisionsCount > 0 {
                        metricChip(
                            "\(snapshot.decisionsCount)",
                            symbol: "bell.badge.fill",
                            tint: snapshot.decisionsUrgent ? .orange : .indigo
                        )
                    }
                    if snapshot.openTasksCount > 0 {
                        metricChip(
                            "\(snapshot.openTasksCount)",
                            symbol: "checklist",
                            tint: snapshot.overdueTasksCount > 0 ? .orange : .teal
                        )
                    }
                }
            }

            if snapshot.items.isEmpty {
                Spacer(minLength: 0)
                Label("Everything is calm right now", systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(snapshot.items.prefix(3)) { item in
                        momentRow(item)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                        .font(.headline)
                    if let title = snapshot.nextEventTitle, let time = snapshot.nextEventTime, time > date {
                        Text("Next: \(title) · \(time.formatted(date: .omitted, time: .shortened))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if snapshot.decisionsCount > 0 {
                    metricChip(
                        sjelCount(snapshot.decisionsCount, "decision"),
                        symbol: "bell.badge.fill",
                        tint: snapshot.decisionsUrgent ? .orange : .indigo
                    )
                }
            }

            Divider().opacity(0.35)

            if snapshot.items.isEmpty {
                Spacer()
                Label("All clear for today", systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(snapshot.items.prefix(5)) { item in
                        momentRow(item)
                    }
                }
            }

            Spacer(minLength: 0)

            HStack {
                Label(
                    snapshot.openTasksCount > 0 ? sjelCount(snapshot.openTasksCount, "task") : "No open tasks",
                    systemImage: "checklist"
                )
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                Spacer()
                Text("Updated \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func momentRow(_ item: SjelTodaySnapshot.Item) -> some View {
        let rowContent = HStack(spacing: 8) {
            Image(systemName: item.symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(item.isLead ? accent : .secondary)
                .frame(width: 18)
                .widgetAccentable(item.isLead)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.caption.weight(item.isLead ? .semibold : .medium))
                    .lineLimit(1)
                if let detail = item.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            renderingMode == .fullColor ? Color.primary.opacity(item.isLead ? 0.08 : 0.04) : Color.clear,
            in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
        )

        return Group {
            if let raw = item.routeURL, let url = URL(string: raw) {
                Link(destination: url) { rowContent }
            } else {
                rowContent
            }
        }
    }

    private func metricChip(_ text: String, symbol: String, tint: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(tint.opacity(0.16), in: Capsule())
            .foregroundStyle(tint)
            .widgetAccentable()
    }
}

// MARK: - Sleep & Recovery Widget View

public struct SjelSleepWidgetView: View {
    @Environment(\.widgetFamily) private var family
    public let snapshot: SjelSleepSnapshot
    public let date: Date

    public init(snapshot: SjelSleepSnapshot, date: Date = Date()) {
        self.snapshot = snapshot
        self.date = date
    }

    private var accent: Color {
        if snapshot.isNightActive { return .indigo }
        guard let hours = snapshot.lastNightHours else { return .indigo }
        if hours >= 7.2 { return .teal }
        if hours >= 6.0 { return .indigo }
        return .orange
    }

    private var isAccessory: Bool {
        #if os(iOS)
        return family == .accessoryCircular || family == .accessoryRectangular || family == .accessoryInline
        #else
        return false
        #endif
    }

    private var formattedLastNight: String {
        guard let hours = snapshot.lastNightHours else { return "—" }
        let whole = Int(hours)
        let mins = Int(((hours - Double(whole)) * 60).rounded())
        return mins > 0 ? "\(whole)h \(mins)m" : "\(whole)h"
    }

    public var body: some View {
        Group {
            #if os(iOS)
            switch family {
            case .accessoryInline:
                Label(
                    snapshot.isNightActive ? "Sleep Night active" : "Sleep \(formattedLastNight)",
                    systemImage: "moon.stars.fill"
                )
            case .accessoryCircular:
                accessoryCircularView
            case .accessoryRectangular:
                accessoryRectangularView
            case .systemSmall:
                smallView
            default:
                mediumView
            }
            #else
            switch family {
            case .systemSmall:
                smallView
            default:
                mediumView
            }
            #endif
        }
        .widgetURL(SjelRoute.sleep.url)
        .containerBackground(for: .widget) {
            if isAccessory {
                Color.clear
            } else {
                SjelWidgetBackdrop(accent: accent)
            }
        }
    }

    private var accessoryCircularView: some View {
        let fraction = min(1.0, max(0.0, (snapshot.lastNightHours ?? 0) / 8.0))
        return Gauge(value: fraction) {
            Image(systemName: "moon.stars.fill")
        } currentValueLabel: {
            if let hours = snapshot.lastNightHours {
                Text(String(format: "%.1f", hours))
                    .font(.caption2.weight(.bold).monospacedDigit())
            } else {
                Text("—")
            }
        }
        .gaugeStyle(.accessoryCircular)
    }

    private var accessoryRectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(snapshot.isNightActive ? "Sleep Night" : "Sleep & Recovery", systemImage: "moon.stars.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            if let wake = snapshot.wakeTarget, snapshot.isNightActive {
                Text("Wake \(wake.formatted(date: .omitted, time: .shortened))")
                    .font(.headline.monospacedDigit())
            } else {
                Text(formattedLastNight)
                    .font(.headline.monospacedDigit())
            }
            if let score = snapshot.recoveryScore {
                Text("\(snapshot.recoveryState ?? "Recovery") \(score)% · \(snapshot.circadianPhase)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(snapshot.circadianPhase)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(snapshot.isNightActive ? "NIGHT" : "SLEEP", systemImage: "moon.stars.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accent)
                    .widgetAccentable()
                Spacer()
                if let score = snapshot.recoveryScore {
                    Text("\(score)%")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(accent)
                        .widgetAccentable()
                }
            }

            if snapshot.isNightActive, let wake = snapshot.wakeTarget {
                Text(wake.formatted(date: .omitted, time: .shortened))
                    .font(.title2.weight(.bold).monospacedDigit())
                Text("Target wake")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text(formattedLastNight)
                    .font(.title2.weight(.bold).monospacedDigit())
                if let avg = snapshot.weekAverageHours {
                    Text(String(format: "7d avg %.1fh", avg))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text(snapshot.circadianPhase)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 0)

            if !snapshot.recentNightHours.isEmpty {
                sleepBars(snapshot.recentNightHours, height: 22)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var mediumView: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label(snapshot.isNightActive ? "Sleep Night" : "Sleep & Recovery", systemImage: "moon.stars.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent)
                    .widgetAccentable()

                Text(snapshot.isNightActive && snapshot.wakeTarget != nil
                     ? "Wake \(snapshot.wakeTarget!.formatted(date: .omitted, time: .shortened))"
                     : formattedLastNight)
                    .font(.title2.weight(.bold).monospacedDigit())

                if let score = snapshot.recoveryScore {
                    Text("\(snapshot.recoveryState ?? "Readiness") \(score)% · \(snapshot.circadianPhase)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(snapshot.circadianPhase)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)

                if let insight = snapshot.insight, !insight.isEmpty {
                    Text(insight)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            VStack(alignment: .trailing, spacing: 6) {
                if let avg = snapshot.weekAverageHours {
                    Text(String(format: "Avg %.1fh", avg))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if snapshot.recentNightHours.isEmpty {
                    Text("No nights logged yet")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 96, height: 54, alignment: .bottomTrailing)
                } else {
                    sleepBars(snapshot.recentNightHours, height: 54)
                        .frame(width: 96)
                    Text("\(min(snapshot.recentNightHours.count, 7)) nights")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sleepBars(_ hours: [Double], height: CGFloat) -> some View {
        let clamped = Array(hours.suffix(7))
        let maxVal = max(9.0, clamped.max() ?? 8.0)
        return HStack(alignment: .bottom, spacing: 4) {
            ForEach(Array(clamped.enumerated()), id: \.offset) { idx, val in
                let isLast = idx == clamped.count - 1
                let barHeight = max(4, CGFloat(val / maxVal) * height)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(isLast ? accent : accent.opacity(0.36))
                    .frame(maxWidth: .infinity)
                    .frame(height: barHeight)
                    .widgetAccentable(isLast)
            }
        }
        .frame(height: height, alignment: .bottom)
    }
}

// MARK: - Next Trip / Commute Widget View

#if os(macOS)
/// The Mac widget with the commute. The iPhone has `NextLegWidgetView`.
public struct SjelTripWidgetView: View {
    @Environment(\.widgetFamily) private var family
    public let snapshot: SjelTripSnapshot
    public let date: Date

    public init(snapshot: SjelTripSnapshot, date: Date = Date()) {
        self.snapshot = snapshot
        self.date = date
    }

    private var accent: Color {
        if snapshot.delayMin >= 10 || snapshot.platformChanged { return .orange }
        return .teal
    }

    private var symbol: String {
        snapshot.isFlight ? "airplane" : "tram.fill"
    }

    private var platformLabel: String {
        snapshot.isFlight ? "Gate" : "Gl."
    }

    /// The ends that the plan knows. Nil when it knows none.
    private var route: String? {
        let ends = [snapshot.origin, snapshot.destination].compactMap { $0 }
        return ends.isEmpty ? nil : ends.joined(separator: " → ")
    }

    public var body: some View {
        Group {
            switch family {
            case .systemSmall:
                smallView
            default:
                mediumView
            }
        }
        .widgetURL(SjelRoute.transit.url)
        .containerBackground(for: .widget) {
            SjelWidgetBackdrop(accent: accent)
        }
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(snapshot.code ?? "TRANSIT", systemImage: symbol)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accent)
                    .widgetAccentable()
                    .lineLimit(1)
                Spacer()
                if snapshot.delayMin > 0 {
                    Text("+\(snapshot.delayMin)m")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.orange)
                }
            }

            if let code = snapshot.code, let departs = snapshot.departs {
                Text(snapshot.destination ?? code)
                    .font(.headline)
                    .lineLimit(2)
                if let origin = snapshot.origin {
                    Text("From \(origin)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                HStack {
                    if departs > date {
                        Text(departs, style: .timer)
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(accent)
                            .widgetAccentable()
                    } else {
                        Text(departs.formatted(date: .omitted, time: .shortened))
                            .font(.subheadline.weight(.bold).monospacedDigit())
                    }
                    Spacer()
                    if let platform = snapshot.platform, !platform.isEmpty {
                        Text("\(platformLabel) \(platform)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((snapshot.platformChanged ? Color.orange : accent).opacity(0.18), in: Capsule())
                            .foregroundStyle(snapshot.platformChanged ? .orange : accent)
                    }
                }
            } else if let commute = snapshot.commuteSummary {
                Text(commute)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Spacer(minLength: 0)
                if let mins = snapshot.commuteDurationMin {
                    Text("\(mins) min P90")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(accent)
                }
            } else {
                Spacer(minLength: 0)
                Text("No upcoming trip")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("Booked legs appear here automatically")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var mediumView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label(snapshot.code ?? "Next Trip", systemImage: symbol)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(accent)
                    .widgetAccentable()
                if let platform = snapshot.platform, !platform.isEmpty {
                    Text("\(platformLabel) \(platform)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background((snapshot.platformChanged ? Color.orange : Color.primary).opacity(0.12), in: Capsule())
                        .foregroundStyle(snapshot.platformChanged ? .orange : .primary)
                }
                Spacer()
                if snapshot.hasBookedLeg {
                    Text(snapshot.delayMin > 0 ? "+\(snapshot.delayMin) min" : "On time")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(accent.opacity(0.18), in: Capsule())
                        .foregroundStyle(accent)
                        .widgetAccentable()
                }
            }

            if let code = snapshot.code, let departs = snapshot.departs {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(route ?? code)
                            .font(.headline)
                            .lineLimit(1)
                        Text(departs.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if departs > date {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(departs, style: .timer)
                                .font(.title3.weight(.bold).monospacedDigit())
                                .foregroundStyle(accent)
                                .widgetAccentable()
                                .multilineTextAlignment(.trailing)
                            Text("until departure")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let note = snapshot.note, !note.isEmpty {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else if let commute = snapshot.commuteSummary {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(commute)
                            .font(.headline)
                            .lineLimit(2)
                        Text("Recommended commute")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let mins = snapshot.commuteDurationMin {
                        Text("\(mins)m")
                            .font(.title2.weight(.bold).monospacedDigit())
                            .foregroundStyle(accent)
                            .widgetAccentable()
                    }
                }
            } else {
                Spacer(minLength: 0)
                Label("No booked trip right now", systemImage: "tram.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("Add a trip note in the vault or check Transit for live routes.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
#endif
#endif
