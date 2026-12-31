import SjelKit
import SoundscapeKit
import SwiftUI

/// The next night on the Sound tab: its times, and Start when bedtime is near. A tap opens the times.
public struct TonightRow: View {
    private let player: SoundscapePlayer
    private let night: SleepCycleController
    /// Opens the page of the running night.
    private let openNight: () -> Void
    @State private var editing = false
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(player: SoundscapePlayer, night: SleepCycleController, openNight: @escaping () -> Void) {
        self.player = player
        self.night = night
        self.openNight = openNight
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let runs = night.phase != .idle
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: SjelSpacing.m)) : AnyLayout(HStackLayout(spacing: SjelSpacing.m))
            layout {
                Button {
                    if runs { openNight() } else { editing = true }
                } label: {
                    HStack(spacing: SjelSpacing.m) {
                        Image(systemName: "moon.stars.fill")
                            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                            .foregroundStyle(nightAccent)
                            .frame(width: 40, height: 40)
                            .background(nightAccent.opacity(0.18), in: .rect(cornerRadius: SjelRadius.inset))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(runs ? runningTitle : "Tonight").font(.subheadline).foregroundStyle(SjelText.secondary)
                            Text(runs ? runningDetail : timesText).font(.title3.weight(.semibold)).monospacedDigit()
                            if !runs { Text(detail(now: context.date)).font(.subheadline).foregroundStyle(SjelText.secondary) }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityHint(runs ? "Opens the night" : "Changes when you sleep and wake")
                .accessibilityIdentifier("soundscape.tonight")
                if !runs, night.isNearBedtime(context.date), !(night.criticalWakeTonight && night.headphoneOnlyWake) {
                    Button("Start") {
                        night.startNight(player: player)
                        openNight()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(nightAccent.readable(in: .light))
                    .accessibilityLabel("Start Night")
                    .accessibilityIdentifier("soundscape.tonight.start")
                }
            }
        }
        .sheet(isPresented: $editing) { SleepTimesSheet(player: player, night: night) }
        .task {
            if night.phase == .idle { await night.refreshCalendar() }
        }
    }

    private var timesText: String { "\(SleepTimes.clock(night.times.bed)) – \(SleepTimes.clock(night.times.wake))" }

    /// The event that wakes me earlier counts more than the length of the night.
    private func detail(now: Date) -> String {
        if let event = night.movingEvent(now: now) {
            return "Up by \(night.windowEnd(after: now).formatted(date: .omitted, time: .shortened)) for \(event.title)"
        }
        return "\(night.times.lengthText), \(night.times.cyclesText(night.profile))"
    }

    private var runningTitle: String {
        switch night.phase {
        case .waking: "Alarm rings"
        case .morning: "Good morning"
        default: "Night runs"
        }
    }

    private var runningDetail: String {
        if night.phase == .morning { return "See your night" }
        return "Alarm by \(night.plan?.windowEnd.formatted(date: .omitted, time: .shortened) ?? "")"
    }
}

/// The sleep plan on its own sheet, without the player around it.
struct SleepTimesSheet: View {
    let player: SoundscapePlayer
    let night: SleepCycleController
    @State private var nap = NapOptions()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        NavigationStack {
            ScrollView {
                SleepSettings(player: player, night: night, nap: $nap).padding(SjelSpacing.l)
            }
            .environment(\.settingsAreCards, true)
            // The sky of the late evening, whenever I plan.
            .sjelBackdrop(hour: 22)
            .navigationTitle("Sleep plan")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("soundscape.settings.close")
                }
            }
        }
        .toggleStyle(.switch)
        .tint(nightAccent.readable(in: colorScheme))
        .presentationDragIndicator(.visible)
        // A pull on the dial must not close the sheet.
        .presentationContentInteraction(.scrolls)
    }
}
