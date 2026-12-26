#if os(iOS)
import SwiftUI
import WidgetKit

/// The next leg on the Home Screen and the Lock Screen. A time names its city when that clock differs from the one of the iPhone.
/// A platform, a delay or a stay shows only when it is known.
public struct NextLegWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    let moment: NextLegSnapshot.Moment
    /// Only a test sets it.
    var testFamily: WidgetFamily?

    public init(_ moment: NextLegSnapshot.Moment, testFamily: WidgetFamily? = nil) {
        self.moment = moment
        self.testFamily = testFamily
    }

    private var size: WidgetFamily { testFamily ?? family }
    private var isAccessory: Bool { size == .accessoryRectangular || size == .accessoryInline }
    private var warns: Bool { moment.leg?.live.map { $0.cancelled || $0.platformChanged || $0.delayMin >= 10 } ?? false }
    private var accent: Color { warns ? warning : calm }
    private var calm: Color { SjelWidgetTint.calm(scheme) }
    private var warning: Color { SjelWidgetTint.warning(scheme) }

    public var body: some View {
        Group {
            if let leg = moment.leg {
                switch size {
                case .accessoryInline: Label("\(leg.title) · \(when(leg))", systemImage: leg.systemImage)
                case .accessoryRectangular: rectangular(leg)
                case .systemSmall: small(leg)
                default: medium(leg)
                }
            } else {
                none
            }
        }
        .widgetURL(SjelRoute.transit.url)
        .containerBackground(for: .widget) { if isAccessory { Color.clear } else { SjelWidgetBackdrop(accent: accent) } }
    }

    // MARK: - Text

    private func isUnderWay(_ leg: NextLegSnapshot.Leg) -> Bool { leg.time.starts.map { $0 <= moment.date } ?? false }

    /// "10:35", "Sat 3 May, 10:35" on another day, "Arrives 12:50 Lisbon" on the way, or the day alone.
    private func when(_ leg: NextLegSnapshot.Leg) -> String {
        if isUnderWay(leg), let end = leg.time.endText() { return "Arrives \(end)" }
        guard let starts = leg.time.starts, let text = leg.time.startText() else {
            return leg.time.endText().map { "\(leg.dayText), until \($0)" } ?? "\(leg.dayText), no time"
        }
        return Calendar.current.isDate(starts, inSameDayAs: moment.date) ? text : "\(leg.dayText), \(text)"
    }

    private func platform(_ leg: NextLegSnapshot.Leg) -> String? {
        leg.live?.platform.flatMap { $0.isEmpty ? nil : "\(leg.platformLabel) \($0)" }
    }

    private func status(_ live: NextLegSnapshot.Live) -> String {
        live.cancelled ? "Cancelled" : live.delayMin > 0 ? "+\(live.delayMin) min" : "On time"
    }

    /// The departure, while it is close enough for a countdown.
    private func countdown(_ leg: NextLegSnapshot.Leg) -> Date? {
        leg.time.starts.flatMap { $0 > moment.date && $0.timeIntervalSince(moment.date) <= NextLegSnapshot.countdown ? $0 : nil }
    }

    /// "Saved 22 Dec, 10:15" once the data is old.
    private func age(_ leg: NextLegSnapshot.Leg) -> String? {
        guard let savedAt = leg.savedAt, leg.isOld(at: moment.date) else { return nil }
        return "Saved \(savedAt.formatted(.dateTime.day().month(.abbreviated).hour().minute()))"
    }

    // MARK: - Parts

    private func pill(_ text: String, _ tint: Color) -> some View {
        Text(text).font(.caption2.weight(.bold).monospacedDigit())
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(tint.opacity(0.18), in: Capsule())
            .foregroundStyle(tint)
    }

    private func title(_ leg: NextLegSnapshot.Leg) -> some View {
        Label(leg.title, systemImage: leg.systemImage).foregroundStyle(accent).widgetAccentable().lineLimit(1)
    }

    private func oldNote(_ text: String) -> some View {
        Label(text, systemImage: "clock.arrow.circlepath").font(.caption2).foregroundStyle(warning).lineLimit(1).minimumScaleFactor(0.8)
    }

    // MARK: - Sizes

    private func rectangular(_ leg: NextLegSnapshot.Leg) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: leg.systemImage)
                Text([leg.title, platform(leg)].compactMap { $0 }.joined(separator: " · ")).lineLimit(1)
            }
            .font(.caption.weight(.semibold)).widgetAccentable()
            if !leg.route.isEmpty { Text(leg.route).font(.caption).lineLimit(1).minimumScaleFactor(0.8) }
            Text(when(leg)).font(.caption.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
            if let age = age(leg) { Text(age).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func small(_ leg: NextLegSnapshot.Leg) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            title(leg).font(.caption.weight(.bold))
            Text(leg.to ?? leg.from ?? leg.tripTitle).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            if leg.to != nil, let from = leg.from { Text("From \(from)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 0)
            Text(when(leg)).font(.subheadline.weight(.bold).monospacedDigit()).lineLimit(2).minimumScaleFactor(0.8)
            if let live = leg.live {
                HStack(spacing: 4) {
                    if let platform = platform(leg) { pill(platform, live.platformChanged ? warning : calm) }
                    if live.cancelled || live.delayMin > 0 { pill(status(live), warning) }
                }
            } else if let stay = leg.stay, age(leg) == nil {
                Label(stay, systemImage: "bed.double").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            if let age = age(leg) { oldNote(age) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func medium(_ leg: NextLegSnapshot.Leg) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                title(leg).font(.subheadline.weight(.bold))
                Spacer(minLength: 4)
                if let live = leg.live {
                    if let platform = platform(leg) { pill(platform, live.platformChanged ? warning : calm) }
                    pill(status(live), live.cancelled || live.delayMin > 0 ? warning : calm)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(leg.route.isEmpty ? leg.tripTitle : leg.route).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                if let departs = countdown(leg) {
                    Text(departs, style: .timer).font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(accent).widgetAccentable()
                        .multilineTextAlignment(.trailing).frame(maxWidth: 96, alignment: .trailing)
                        .accessibilityLabel("Until departure")
                }
            }
            Text(isUnderWay(leg) || leg.time.isUnknown ? when(leg) : [leg.dayText, leg.time.text()].compactMap { $0 }.joined(separator: ", "))
                .font(.subheadline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Text(leg.tripTitle).lineLimit(1)
                if let seat = leg.seat { Label(seat, systemImage: "carseat.right").lineLimit(1) }
                if let stay = leg.stay { Label(stay, systemImage: "bed.double").lineLimit(1) }
            }
            .font(.caption2).foregroundStyle(.secondary)
            if let age = age(leg) { oldNote(age) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var none: some View {
        let label = Label("No upcoming trip", systemImage: "suitcase")
        if isAccessory {
            label.font(.caption.weight(.semibold))
        } else {
            VStack(alignment: .leading, spacing: 4) {
                label.font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text("Open Travel to load the next one.").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}
#endif
