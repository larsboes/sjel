import SoundscapeKit
import Charts
import SjelKit
import SwiftUI

struct MorningSummary: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let record: NightRecord
    let onRate: (WakeFeeling) -> Void
    let onDone: () -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                Text(record.sessionKind.isNap ? record.sessionKind.title : "Good morning")
                    .font(.largeTitle.weight(.semibold))
                if let wake = record.wake {
                    Text("Up at \(wake.formatted(date: .omitted, time: .shortened)) · \(record.reason?.label ?? "")")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.85))
                }
                HStack(spacing: 24) {
                    if record.sleptHours < 1.5 {
                        stat("\(Int((record.sleptHours * 60).rounded())) min", "asleep")
                    } else {
                        stat(String(format: "%.1f h", record.sleptHours), "asleep")
                    }
                    if !record.sessionKind.isNap, let cycles = record.cycles {
                        stat(String(format: "%.2f", cycles), "cycles")
                    }
                    stat("\(Int(record.cycleMinutes.rounded())) min", "per cycle")
                }
                MovementChart(record: record, interactive: true)
                    .frame(height: 126)
                Text("Bars show phone movement per minute; dashed lines mark planned cycle ends. Drag to inspect.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.78))
                VStack(alignment: .leading, spacing: 8) {
                    Text("How did you wake up?")
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 8) {
                        ForEach(WakeFeeling.allCases, id: \.self) { feeling in
                            let selected = record.feeling == feeling
                            Button {
                                withAnimation(reduceMotion ? nil : .snappy) { onRate(feeling) }
                            } label: {
                                VStack(spacing: 4) {
                                    Image(systemName: feeling.systemImage)
                                        .font(.title3)
                                        .symbolEffect(.bounce, value: reduceMotion ? false : selected)
                                    Text(feeling.title).font(.caption)
                                }
                                .frame(maxWidth: .infinity, minHeight: 58)
                                .background(selected ? dawnAccent.opacity(0.35) : .white.opacity(0.10),
                                            in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous)
                                    .strokeBorder(selected ? dawnAccent : .clear, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                Button(action: onDone) {
                    Text("Done")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(.white.opacity(0.16), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(22)
        }
        .scrollBounceBehavior(.basedOnSize)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .foregroundStyle(.white)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title2.weight(.semibold).monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.white.opacity(0.6))
        }
    }
}

struct MovementChart: View {
    let record: NightRecord
    var interactive: Bool = false

    @State private var selectedMinute: Int?

    private struct EpochPoint: Identifiable {
        let minute: Int
        let value: Int
        var id: Int { minute }
    }

    private var points: [EpochPoint] {
        record.movement.epochs.enumerated().map { EpochPoint(minute: $0.offset, value: Int($0.element)) }
    }

    private var cycleEndMinutes: [Double] {
        guard let onset = record.onset else { return [] }
        let total = Double(record.movement.epochs.count)
        guard total > 0 else { return [] }
        var result: [Double] = []
        var k = 1.0
        while true {
            let end = onset.addingTimeInterval(k * record.cycleMinutes * 60)
            let m = end.timeIntervalSince(record.movement.start) / 60
            if m > total { break }
            if m >= 0 { result.append(m) }
            k += 1
        }
        return result
    }

    private var peakY: Int {
        max(Int(record.movement.epochs.max() ?? 1), 12)
    }

    private var selectedPoint: EpochPoint? {
        guard let selectedMinute,
              selectedMinute >= 0,
              selectedMinute < record.movement.epochs.count else { return nil }
        return EpochPoint(minute: selectedMinute, value: Int(record.movement.epochs[selectedMinute]))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if interactive, let point = selectedPoint {
                let time = record.movement.start.addingTimeInterval(Double(point.minute) * 60)
                HStack(spacing: 6) {
                    Text(time.formatted(date: .omitted, time: .shortened))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                    Text("·")
                        .foregroundStyle(.white.opacity(0.4))
                    Text("\(point.value) jolts")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(point.value >= Int(MovementLog.activeEpoch) ? dawnAccent : .white.opacity(0.7))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.white.opacity(0.10), in: Capsule())
            }

            chartBody
        }
    }

    @ViewBuilder
    private var chartBody: some View {
        let base = Chart {
            ForEach(points) { point in
                BarMark(
                    x: .value("Minute", point.minute),
                    y: .value("Movement", max(1, point.value)),
                    width: .automatic
                )
                .foregroundStyle(
                    point.value >= Int(MovementLog.activeEpoch)
                        ? nightAccent.opacity(0.88)
                        : nightAccent.opacity(0.35)
                )
            }
            ForEach(cycleEndMinutes, id: \.self) { minute in
                RuleMark(x: .value("Cycle End", minute))
                    .foregroundStyle(.white.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            if let point = selectedPoint {
                RuleMark(x: .value("Selected", point.minute))
                    .foregroundStyle(dawnAccent.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
        }
        .chartYScale(domain: 0...peakY)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .padding(.vertical, 4)
        .padding(.horizontal, 2)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: SjelRadius.inset))

        if interactive {
            base.chartXSelection(value: $selectedMinute)
        } else {
            base
        }
    }
}

struct SleepHistorySheet: View {
    @Bindable var night: SleepCycleController
    @Environment(\.dismiss) private var dismiss
    @State private var archive: [SleepCycleArchive.Session] = []
    @State private var archiveFailed = false

    private var recentDurationPoints: [(index: Int, label: String, hours: Double)] {
        night.history.prefix(14).reversed().enumerated().map { idx, record in
            let label = record.bedtime.formatted(.dateTime.weekday(.abbreviated))
            return (idx, label, record.sleptHours)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Sleep Profile") {
                    LabeledContent("Cycle length", value: "\(Int(night.profile.cycleMinutes.rounded())) min")
                    LabeledContent("Onset latency", value: "\(Int(night.profile.latencyMinutes.rounded())) min")
                    if let avgHours = night.averageSleptHours {
                        LabeledContent("14-night average", value: String(format: "%.1f h", avgHours))
                    }
                    if let avgCycles = night.averageCycles {
                        LabeledContent("Avg cycles", value: String(format: "%.2f", avgCycles))
                    }
                    LabeledContent("Early wake", value: night.allowEarlyWake ? "On (movement / wrist)" : "Off (calibrated)")
                }

                if recentDurationPoints.count >= 2 {
                    Section("Recent Duration") {
                        Chart(recentDurationPoints, id: \.index) { item in
                            BarMark(
                                x: .value("Night", item.index),
                                y: .value("Hours", item.hours)
                            )
                            .foregroundStyle(nightAccent.gradient)
                            .cornerRadius(4)
                        }
                        .chartXAxis(.hidden)
                        .chartYAxis {
                            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                                AxisGridLine()
                                AxisValueLabel {
                                    if let h = value.as(Double.self) {
                                        Text("\(Int(h.rounded()))h")
                                            .font(.caption2)
                                    }
                                }
                            }
                        }
                        .frame(height: 110)
                        .padding(.vertical, 4)
                    }
                }

                Section("Recent Sessions") {
                    ForEach(night.history.prefix(20)) { record in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(record.sessionKind.title, systemImage: record.sessionKind.systemImage)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(record.bedtime.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 12) {
                                Text(record.sleptHours < 1.5
                                     ? "\(Int((record.sleptHours * 60).rounded())) min"
                                     : String(format: "%.1f h", record.sleptHours))
                                if !record.sessionKind.isNap, let cycles = record.cycles {
                                    Text(String(format: "%.2f cycles", cycles))
                                }
                                if let reason = record.reason {
                                    Text(reason.label)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let feeling = record.feeling {
                                    Image(systemName: feeling.systemImage)
                                        .foregroundStyle(dawnAccent)
                                }
                            }
                            .font(.caption)
                            if !record.movement.epochs.isEmpty {
                                MovementChart(record: record)
                                    .frame(height: 44)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                if archiveFailed || !archive.isEmpty {
                    Section("Imported History") {
                        if archiveFailed {
                            Text("Couldn’t read the Sleep Cycle archive.")
                                .foregroundStyle(.secondary)
                        } else {
                            NavigationLink {
                                SleepCycleArchiveList(sessions: archive)
                            } label: {
                                LabeledContent("Sleep Cycle", value: "\(archive.count) sessions")
                            }
                        }
                    }
                }
            }
            .task {
                guard night.hasSleepCycleArchive else { return }
                do {
                    archive = try SleepCycleArchive.load(from: night.sleepCycleArchiveURL)
                } catch {
                    archiveFailed = true
                }
            }
            .navigationTitle("Sleep History")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .preferredColorScheme(.dark)
        }
    }
}

private struct SleepCycleArchiveList: View {
    let sessions: [SleepCycleArchive.Session]

    var body: some View {
        List(sessions) { session in
            DisclosureGroup {
                LabeledContent("Ended", value: String(session.end.prefix(16)))
                if session.regularityPercent >= 0 {
                    LabeledContent("Regularity", value: "\(session.regularityPercent)%")
                }
                LabeledContent("In bed", value: duration(session.inBedSeconds))
                LabeledContent("Time to fall asleep", value: duration(session.onsetSeconds))
                LabeledContent("Awake", value: duration(session.awakeSeconds))
                LabeledContent("Dream", value: duration(session.dreamSeconds))
                LabeledContent("Light", value: duration(session.lightSeconds))
                LabeledContent("Deep", value: duration(session.deepSeconds))
                LabeledContent("Snoring", value: duration(session.snoreSeconds))
            } label: {
                VStack(alignment: .leading) {
                    Text(session.start.prefix(16))
                    Text("\(duration(session.asleepSeconds)) asleep · \(session.qualityPercent)% quality")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Sleep Cycle Archive")
    }

    private func duration(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}
