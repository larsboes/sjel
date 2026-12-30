#if canImport(WidgetKit)
import SoundscapeKit
import AppIntents
#if canImport(RelevanceKit)
import RelevanceKit
#endif
import SwiftUI
import WidgetKit

/// Shared WidgetKit entry, provider, views, and Control Center value provider for Soundscape
/// across iOS and macOS (single source of truth).
public struct SoundscapeWidgetEntry: TimelineEntry, Sendable {
    public let date: Date
    public let snapshot: SoundscapeSharedSnapshot

    public init(date: Date, snapshot: SoundscapeSharedSnapshot) {
        self.date = date
        self.snapshot = snapshot
    }
}

public struct SoundscapeWidgetProvider: TimelineProvider {
    private let store = SoundscapeSharedStore()

    public init() {}

    public func placeholder(in context: Context) -> SoundscapeWidgetEntry {
        SoundscapeWidgetEntry(date: Date(), snapshot: SoundscapeSharedSnapshot())
    }

    public func getSnapshot(in context: Context, completion: @escaping (SoundscapeWidgetEntry) -> Void) {
        completion(SoundscapeWidgetEntry(date: Date(), snapshot: store.load()))
    }

    public func getTimeline(in context: Context, completion: @escaping (Timeline<SoundscapeWidgetEntry>) -> Void) {
        let now = Date()
        let entry = SoundscapeWidgetEntry(date: now, snapshot: store.load())
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }

    #if canImport(RelevanceKit)
    public func relevance() async -> WidgetRelevance<Void> {
        let cal = Calendar.current
        let now = Date()
        guard let start = cal.date(bySettingHour: 9, minute: 0, second: 0, of: now),
              let end = cal.date(bySettingHour: 18, minute: 0, second: 0, of: now)
        else {
            return WidgetRelevance([])
        }
        return WidgetRelevance([
            WidgetRelevanceAttribute(context: .date(range: start...end, kind: .scheduled))
        ])
    }
    #endif
}

/// Live state read by stateful Control Center toggles (`ControlWidgetToggle`).
public struct SoundscapeControlValue: Sendable {
    public let isPlaying: Bool
    public let modeTitle: String
    public let modeSymbol: String

    public init(isPlaying: Bool, modeTitle: String, modeSymbol: String) {
        self.isPlaying = isPlaying
        self.modeTitle = modeTitle
        self.modeSymbol = modeSymbol
    }
}

public struct SoundscapeControlValueProvider: ControlValueProvider {
    public init() {}

    public var previewValue: SoundscapeControlValue {
        SoundscapeControlValue(isPlaying: true, modeTitle: "Focus", modeSymbol: "waveform")
    }

    public func currentValue() async throws -> SoundscapeControlValue {
        let snap = SoundscapeSharedStore().load()
        return SoundscapeControlValue(
            isPlaying: snap.isPlaying,
            modeTitle: snap.title,
            modeSymbol: snap.mode.systemImage
        )
    }
}

public struct SoundscapeWidgetEntryView: View {
    public var entry: SoundscapeWidgetEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    public init(entry: SoundscapeWidgetEntry) {
        self.entry = entry
    }

    private var isFullColor: Bool { renderingMode == .fullColor }

    private var primaryTextColor: Color {
        isFullColor ? .white : .primary
    }

    private var secondaryTextColor: Color {
        isFullColor ? .white.opacity(0.75) : .secondary
    }

    private var quickModes: [SoundscapeMode] {
        let candidates = entry.snapshot.pinnedModes.filter { $0 != .bedside && $0 != .adaptive }
        let fallback: [SoundscapeMode] = [.focus, .ocean, .sleep]
        let list = candidates.isEmpty ? fallback : candidates
        let limit: Int
        switch family {
        case .systemLarge: limit = 6
        #if os(macOS)
        case .systemExtraLarge: limit = 6
        #endif
        default: limit = 3
        }
        return Array(list.prefix(limit))
    }

    private var isAccessory: Bool {
        #if os(iOS)
        return family == .accessoryCircular || family == .accessoryRectangular || family == .accessoryInline
        #else
        return false
        #endif
    }

    private var activeEndDate: Date? {
        if let alarm = entry.snapshot.headphoneAlarmTargetDate, alarm > entry.date {
            return alarm
        }
        if let end = entry.snapshot.sessionEndDate, end > entry.date {
            return end
        }
        return nil
    }

    private var timerColor: Color {
        entry.snapshot.headphoneAlarmTargetDate != nil ? .orange : entry.snapshot.mode.accentColor
    }

    public var body: some View {
        let mode = entry.snapshot.mode
        Group {
            #if os(iOS)
            switch family {
            case .accessoryInline:
                Label("\(entry.snapshot.title) · \(entry.snapshot.circadianPhase)", systemImage: mode.systemImage)
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    if entry.snapshot.isPlaying {
                        Circle()
                            .strokeBorder(.primary.opacity(0.45), lineWidth: 2)
                            .padding(2)
                    }
                    Image(systemName: entry.snapshot.isPlaying ? "waveform" : mode.systemImage)
                        .font(.title3.weight(.semibold))
                }
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: mode.systemImage)
                        Text(entry.snapshot.title)
                            .font(.headline)
                    }
                    if let endDate = activeEndDate {
                        Text(endDate, style: .timer)
                            .font(.caption.monospacedDigit())
                    } else {
                        Text(entry.snapshot.circadianPhase)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let health = entry.snapshot.healthSummary {
                        Text("\(health.recoveryState.rawValue) \(health.recoveryScore)%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            case .systemSmall:
                smallView(mode: mode)
            case .systemLarge:
                largeView(mode: mode)
            default:
                mediumView(mode: mode)
            }
            #else
            switch family {
            case .systemSmall:
                smallView(mode: mode)
            case .systemLarge, .systemExtraLarge:
                largeView(mode: mode)
            default:
                mediumView(mode: mode)
            }
            #endif
        }
        .widgetURL(URL(string: "sjel://soundscape"))
        .containerBackground(for: .widget) {
            if isAccessory || !isFullColor {
                Color.clear
            } else {
                ZStack {
                    Color(red: 0.04, green: 0.05, blue: 0.08)
                    RadialGradient(
                        colors: [mode.accentColor.opacity(0.28), mode.secondaryColor.opacity(0.22), .clear],
                        center: .topTrailing,
                        startRadius: 10,
                        endRadius: 240
                    )
                }
            }
        }
    }

    private func smallView(mode: SoundscapeMode) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                ZStack {
                    Circle()
                        .fill(mode.accentColor.opacity(0.22))
                        .frame(width: 28, height: 28)
                    Image(systemName: mode.systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(mode.accentColor)
                }
                .widgetAccentable()
                Spacer()
                Button(intent: ToggleSoundscapeIntent()) {
                    Image(systemName: entry.snapshot.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(mode.accentColor)
                        .widgetAccentable()
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 2)

            Text(entry.snapshot.title)
                .font(.headline)
                .foregroundStyle(primaryTextColor)
                .lineLimit(1)
            if let endDate = activeEndDate {
                Text(endDate, style: .timer)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(timerColor)
                    .widgetAccentable()
            } else {
                Text(entry.snapshot.circadianPhase)
                    .font(.caption2)
                    .foregroundStyle(secondaryTextColor)
            }

            if let health = entry.snapshot.healthSummary {
                Text("\(health.recoveryState.rawValue) · \(health.recoveryScore)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(mode.accentColor)
                    .widgetAccentable()
            }
        }
    }

    private func mediumView(mode: SoundscapeMode) -> some View {
        HStack(spacing: 14) {
            CircadianCurveView(date: entry.date, accent: mode.accentColor, isFullColor: isFullColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Image(systemName: mode.systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(mode.accentColor)
                        .widgetAccentable()
                    Text(entry.snapshot.title)
                        .font(.headline)
                        .foregroundStyle(primaryTextColor)
                        .lineLimit(1)
                    Spacer()
                    Button(intent: ToggleSoundscapeIntent()) {
                        Image(systemName: entry.snapshot.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.title2)
                            .foregroundStyle(mode.accentColor)
                            .widgetAccentable()
                    }
                    .buttonStyle(.plain)
                }

                if let endDate = activeEndDate {
                    Text(endDate, style: .timer)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(timerColor)
                        .widgetAccentable()
                } else {
                    Text(entry.snapshot.circadianPhase)
                        .font(.caption)
                        .foregroundStyle(secondaryTextColor)
                }

                if let health = entry.snapshot.healthSummary {
                    Text("\(health.recoveryState.rawValue) · \(health.recoveryScore)%")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(mode.accentColor)
                        .widgetAccentable()
                }

                Spacer(minLength: 0)

                HStack(spacing: 5) {
                    ForEach(quickModes, id: \.id) { quick in
                        modePill(quick, selected: quick == mode)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func largeView(mode: SoundscapeMode) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(mode.accentColor.opacity(0.24))
                        .frame(width: 38, height: 38)
                    Image(systemName: mode.systemImage)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(mode.accentColor)
                }
                .widgetAccentable()
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.snapshot.title)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(primaryTextColor)
                    Text(entry.snapshot.circadianPhase)
                        .font(.caption)
                        .foregroundStyle(secondaryTextColor)
                }
                Spacer()
                if let endDate = activeEndDate {
                    Text(endDate, style: .timer)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(timerColor)
                        .widgetAccentable()
                }
                Button(intent: ToggleSoundscapeIntent()) {
                    Image(systemName: entry.snapshot.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(mode.accentColor)
                        .widgetAccentable()
                }
                .buttonStyle(.plain)
            }

            CircadianCurveView(date: entry.date, accent: mode.accentColor, isFullColor: isFullColor)
                .frame(height: 110)

            if let health = entry.snapshot.healthSummary {
                HStack(spacing: 10) {
                    statChip("Recovery", "\(health.recoveryScore)%", accent: mode.accentColor)
                    if let sleepHours = health.lastSleepHours {
                        statChip("Sleep", String(format: "%.1fh", sleepHours), accent: mode.accentColor)
                    }
                    if let hrv = health.hrvMs {
                        statChip("HRV", "\(Int(hrv.rounded())) ms", accent: mode.accentColor)
                    }
                }
            }

            Spacer(minLength: 0)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(quickModes, id: \.id) { quick in
                    modePill(quick, selected: quick == mode)
                }
            }
        }
    }

    private func statChip(_ title: String, _ value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(secondaryTextColor)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(accent)
                .widgetAccentable()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background((isFullColor ? Color.white : Color.primary).opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func modePill(_ quick: SoundscapeMode, selected: Bool) -> some View {
        Button(intent: SetSoundscapeModeIntent(mode: quick)) {
            Text(quick.title)
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    selected ? quick.accentColor.opacity(0.35) : (isFullColor ? Color.white : Color.primary).opacity(0.10),
                    in: Capsule()
                )
                .foregroundStyle(primaryTextColor)
                .widgetAccentable(selected)
        }
        .buttonStyle(.plain)
    }
}

private struct CircadianCurveView: View {
    let date: Date
    let accent: Color
    let isFullColor: Bool

    var body: some View {
        let cal = Calendar.current
        let hour = Double(cal.component(.hour, from: date)) + Double(cal.component(.minute, from: date)) / 60.0
        let h0 = Int(floor(hour - 1))
        let labels = [h0, h0 + 1, h0 + 2].map { (($0 % 24) + 24) % 24 }
        let lineBase = isFullColor ? Color.white : Color.primary

        VStack(spacing: 4) {
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                ZStack {
                    Path { path in
                        let steps = 40
                        for i in 0...steps {
                            let frac = Double(i) / Double(steps)
                            let sampleHour = hour - 1.5 + frac * 3.0
                            let yNorm = 0.5 - 0.36 * sin((sampleHour - 7.0) / 12.0 * .pi * 2.0)
                            let pt = CGPoint(x: frac * w, y: yNorm * h)
                            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                        }
                    }
                    .stroke(
                        LinearGradient(colors: [lineBase.opacity(0.35), accent, lineBase.opacity(0.35)], startPoint: .leading, endPoint: .trailing),
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
                    )
                    .widgetAccentable()

                    Rectangle()
                        .fill(lineBase.opacity(0.22))
                        .frame(width: 1)
                        .position(x: w * 0.5, y: h * 0.5)

                    let nowY = (0.5 - 0.36 * sin((hour - 7.0) / 12.0 * .pi * 2.0)) * h
                    Circle()
                        .fill(accent)
                        .frame(width: 7, height: 7)
                        .shadow(color: accent, radius: 4)
                        .position(x: w * 0.5, y: nowY)
                        .widgetAccentable()
                }
            }

            HStack {
                ForEach(labels, id: \.self) { hr in
                    Text("\(hr)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(lineBase.opacity(0.45))
                    if hr != labels.last { Spacer() }
                }
            }
        }
    }
}
#endif
