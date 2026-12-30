#if canImport(WidgetKit)
import SwiftUI
import WidgetKit

/// The two text colours of the widgets. The system's teal and orange are too pale on the light backdrop.
enum SjelWidgetTint {
    static func calm(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(red: 0.44, green: 0.84, blue: 0.85) : Color(red: 0.04, green: 0.43, blue: 0.46) }
    static func warning(_ scheme: ColorScheme) -> Color { scheme == .dark ? .orange : Color(red: 0.66, green: 0.29, blue: 0) }
}

private extension WidgetFamily {
    var isOnLockScreen: Bool {
        #if os(iOS)
        self == .accessoryRectangular || self == .accessoryInline || self == .accessoryCircular
        #else
        false
        #endif
    }
}

/// "Saved 14:20" under data that is old.
private struct OldNote: View {
    @Environment(\.colorScheme) private var scheme
    let savedAt: Date
    let now: Date
    var body: some View {
        let time = Calendar.current.isDate(savedAt, inSameDayAs: now) ? savedAt.formatted(date: .omitted, time: .shortened)
            : savedAt.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        Label("Saved \(time)", systemImage: "clock.arrow.circlepath")
            .font(.caption).foregroundStyle(SjelWidgetTint.warning(scheme)).lineLimit(1).minimumScaleFactor(0.8)
    }
}

/// The most important thing now, and what follows. The Lock Screen shows no title from the calendar, the tasks or the decisions.
public struct NowWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    let moment: NowMoment
    /// Only a test sets it.
    var testFamily: WidgetFamily?

    public init(_ moment: NowMoment, testFamily: WidgetFamily? = nil) { (self.moment, self.testFamily) = (moment, testFamily) }

    private var size: WidgetFamily { testFamily ?? family }
    private var accent: Color { moment.isUnknown ? SjelWidgetTint.warning(scheme) : SjelWidgetTint.calm(scheme) }

    public var body: some View {
        Group {
            switch size {
            #if os(iOS)
            case .accessoryInline: Label([openTitle, startText].compactMap(\.self).joined(separator: " · "), systemImage: moment.symbol)
            case .accessoryRectangular: rectangular
            #endif
            case .systemSmall: small
            case .systemMedium: wide(rows: 3)
            default: wide(rows: 7)
            }
        }
        .widgetURL(moment.route.url)
        .containerBackground(for: .widget) { if size.isOnLockScreen { Color.clear } else { SjelWidgetBackdrop(accent: accent) } }
    }

    // MARK: - Text

    /// The title, or only the kind where others can read it.
    private var openTitle: String { moment.isPrivate ? moment.kind : moment.title }

    private func clock(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDate(date, inSameDayAs: moment.date) ? time : "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }
    private var startText: String? { moment.start.map(clock) }

    /// "42 min", counted by the system between two entries.
    @ViewBuilder private var countdown: some View {
        if moment.countsDown, let start = moment.start {
            Text(.currentDate, format: .offset(to: start, allowedFields: [.minute], sign: .never))
                .monospacedDigit().foregroundStyle(accent).widgetAccentable().lineLimit(1)
        }
    }

    // MARK: - Parts

    private var caption: some View {
        Label(moment.kind, systemImage: moment.symbol)
            .font(.caption.weight(.semibold)).foregroundStyle(accent).widgetAccentable().lineLimit(1).minimumScaleFactor(0.8)
    }

    private func title(lines: Int) -> some View {
        Text(moment.title).font(.headline).lineLimit(lines).minimumScaleFactor(0.85).privacySensitive(moment.isPrivate)
    }

    @ViewBuilder private var when: some View {
        if let startText {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(startText).font(.title3.weight(.semibold).monospacedDigit())
                countdown.font(.subheadline.weight(.semibold))
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        } else if let detail = moment.detail {
            Text(detail).font(.subheadline).foregroundStyle(SjelText.secondary).lineLimit(2).minimumScaleFactor(0.85).privacySensitive(moment.isPrivate)
        }
    }

    private func row(_ item: NowMoment.Following) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(clock(item.start)).foregroundStyle(SjelText.secondary).monospacedDigit()
            Text(item.title).privacySensitive()
        }
        .font(.subheadline).lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Sizes

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            caption
            title(lines: 2)
            when
            Spacer(minLength: 0)
            if let savedAt = moment.savedAt {
                OldNote(savedAt: savedAt, now: moment.date)
            } else if let next = moment.following.first {
                HStack(spacing: 4) {
                    Text(clock(next.start)).monospacedDigit()
                    Text(next.title).privacySensitive()
                }
                .font(.caption).foregroundStyle(SjelText.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// The lead on the left, the rest of the day on the right.
    private func wide(rows: Int) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                caption
                title(lines: 3)
                when
                Spacer(minLength: 0)
                if let savedAt = moment.savedAt { OldNote(savedAt: savedAt, now: moment.date) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            if !moment.following.isEmpty || moment.dueTasksCount > 0 || moment.needsCount > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(moment.following.prefix(rows).enumerated()), id: \.offset) { row($1) }
                    if moment.dueTasksCount > 0 {
                        let text = moment.dueTasks.first.map { moment.dueTasksCount > 1 ? "\($0) +\(moment.dueTasksCount - 1)" : $0 }
                            ?? "\(moment.dueTasksCount) tasks due"
                        Label(text, systemImage: "checklist")
                            .font(.caption).foregroundStyle(SjelText.secondary).lineLimit(1).privacySensitive()
                    }
                    Spacer(minLength: 0)
                    if moment.needsCount > 0 {
                        Label("\(moment.needsCount) need you", systemImage: "bell.badge").font(.caption).foregroundStyle(SjelText.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(moment.isPrivate ? "Now" : moment.kind, systemImage: moment.symbol).font(.caption.weight(.semibold)).widgetAccentable().lineLimit(1)
            Text(openTitle).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            if let startText {
                HStack(spacing: 4) {
                    Text(startText).monospacedDigit()
                    countdown
                }
                .font(.subheadline).lineLimit(1)
            } else if !moment.isPrivate, let detail = moment.detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// How many decisions and failed nightly checks wait, with the most urgent one. Quiet when nothing waits. The Lock Screen shows only the number.
public struct NeedsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    let moment: NowMoment
    /// Only a test sets it.
    var testFamily: WidgetFamily?

    public init(_ moment: NowMoment, testFamily: WidgetFamily? = nil) { (self.moment, self.testFamily) = (moment, testFamily) }

    private var size: WidgetFamily { testFamily ?? family }
    private var isUrgent: Bool { moment.needs.first?.urgent ?? false }
    private var accent: Color { isUrgent || moment.needsProblem != nil ? SjelWidgetTint.warning(scheme) : SjelWidgetTint.calm(scheme) }
    private var symbol: String { moment.needsProblem != nil ? "questionmark.circle" : moment.needsCount == 0 ? "checkmark.circle" : isUrgent ? "exclamationmark.triangle.fill" : "bell.badge" }
    private var count: String { moment.needsProblem != nil ? "?" : "\(moment.needsCount)" }
    private var summary: String {
        moment.needsProblem != nil ? "Unknown" : moment.needsCount == 0 ? "Nothing waits" : "\(moment.needsCount) need you"
    }

    public var body: some View {
        Group {
            switch size {
            #if os(iOS)
            case .accessoryInline: Label(summary, systemImage: symbol)
            case .accessoryCircular:
                VStack(spacing: 0) {
                    Image(systemName: symbol).font(.caption)
                    Text(count).font(.title2.weight(.semibold).monospacedDigit())
                }
                .widgetAccentable()
                .accessibilityElement(children: .ignore).accessibilityLabel(summary)
            #endif
            default: small
            }
        }
        .widgetURL(SjelRoute.mac(.needsYou).url)
        .containerBackground(for: .widget) { if size.isOnLockScreen { Color.clear } else { SjelWidgetBackdrop(accent: accent) } }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Needs you", systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(accent).widgetAccentable()
            if let need = moment.needs.first, moment.needsProblem == nil {
                Text("\(moment.needsCount)").font(.largeTitle.weight(.semibold).monospacedDigit())
                Text(need.title).font(.subheadline).lineLimit(2).minimumScaleFactor(0.85).privacySensitive()
            } else {
                Text(summary).font(.headline)
                if let problem = moment.needsProblem { Text(problem).font(.subheadline).foregroundStyle(SjelText.secondary).lineLimit(2) }
            }
            Spacer(minLength: 0)
            if let savedAt = moment.savedAt { OldNote(savedAt: savedAt, now: moment.date) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Homelab health: "All well" when quiet, or the one thing that needs attention.
public struct HomelabWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    let moment: NowMoment
    var testFamily: WidgetFamily?

    public init(_ moment: NowMoment, testFamily: WidgetFamily? = nil) { (self.moment, self.testFamily) = (moment, testFamily) }

    private var size: WidgetFamily { testFamily ?? family }
    private var status: NowMoment.HomelabStatus { moment.homelab }
    private var isAlert: Bool { status.problemCount > 0 || status.isUnknown }
    private var accent: Color { isAlert ? SjelWidgetTint.warning(scheme) : SjelWidgetTint.calm(scheme) }
    private var symbol: String { status.isUnknown ? "questionmark.circle" : status.problemCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle" }

    public var body: some View {
        Group {
            switch size {
            #if os(iOS)
            case .accessoryInline: Label(status.summary, systemImage: symbol)
            case .accessoryCircular:
                VStack(spacing: 0) {
                    Image(systemName: symbol).font(.caption)
                    Text(status.isUnknown ? "?" : status.problemCount == 0 ? "OK" : "\(status.problemCount)")
                        .font(.title3.weight(.semibold).monospacedDigit())
                }
                .widgetAccentable()
                .accessibilityElement(children: .ignore).accessibilityLabel("Homelab: \(status.summary)")
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Label("Homelab", systemImage: symbol).font(.caption.weight(.semibold)).widgetAccentable().lineLimit(1)
                    Text(status.summary).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    if let detail = status.detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            #endif
            default: small
            }
        }
        .widgetURL(SjelRoute.homelab.url)
        .containerBackground(for: .widget) { if size.isOnLockScreen { Color.clear } else { SjelWidgetBackdrop(accent: accent) } }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Homelab", systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(accent).widgetAccentable()
            Text(status.summary).font(.headline).lineLimit(2).minimumScaleFactor(0.85)
            if let detail = status.detail {
                Text(detail).font(.subheadline).foregroundStyle(SjelText.secondary).lineLimit(2).minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
            if let savedAt = moment.savedAt { OldNote(savedAt: savedAt, now: moment.date) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
#endif
