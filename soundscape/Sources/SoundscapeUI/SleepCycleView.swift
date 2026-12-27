import SoundscapeKit
import SjelKit
import SwiftUI

let nightAccent = Color(red: 0.62, green: 0.58, blue: 1.0)
let dawnAccent = Color(red: 1.0, green: 0.66, blue: 0.38)

/// The nap override belongs to this player, not the saved overnight alarm.
struct NapOptions {
    var cycles = 1
    var headphonesOnly = false

    @MainActor
    func minutes(for night: SleepCycleController) -> Int {
        switch night.selectedPlanKind {
        case .cycleNap:
            Int((Double(cycles) * night.profile.cycleMinutes + min(night.profile.latencyMinutes, 8)).rounded())
        case .powerNap:
            SleepSessionKind.powerNap.minuteChoices.contains(night.napMinutes) ? night.napMinutes : 25
        case .timedNap, .overnight:
            night.napMinutes
        }
    }
}

/// Keep the actual plan, warnings and start action together, outside the settings sheet.
struct SleepPlanPanel: View {
    @Bindable var player: SoundscapePlayer
    @Bindable var night: SleepCycleController
    let nap: NapOptions
    let edit: () -> Void
    @State private var showsHistory = false

    private struct CalendarOptions: Equatable {
        let enabled: Bool
        let critical: Bool
        let readyMinutes: Int
        let wakeHour: Int
        let wakeMinute: Int
    }

    /// The night sound plays, not another sound that was on before the page opened.
    private var previews: Bool { player.isPlaying && player.mode.anchor == .sleep }

    private var overnight: Bool { night.selectedPlanKind == .overnight }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                SjelCard {
                    WakeTime(night: night, nap: nap, now: context.date)
                    if overnight { calendarRow(now: context.date) }
                    startButton
                    WakeRouteStatus(player: player, night: night, nap: nap)
                    #if os(iOS)
                    if overnight { AlarmOutputNotesView(player: player, night: night) }
                    #endif
                    if player.isPlaying && !previews {
                        Label("\(player.mode.title) plays until you start or preview.", systemImage: "waveform")
                            .font(.subheadline).foregroundStyle(SjelText.secondary)
                    }
                }
                HStack {
                    Text("Plan").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Sleep history", systemImage: "chart.bar.xaxis") { showsHistory = true }
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("soundscape.sleep.history")
                }
                SjelCard {
                    planRows(now: context.date)
                }
            }
        }
        .sheet(isPresented: $showsHistory) { SleepHistorySheet(night: night) }
        .task(id: CalendarOptions(enabled: night.useCalendar, critical: night.criticalWakeTonight,
                                  readyMinutes: night.readyMinutes, wakeHour: night.wakeHour, wakeMinute: night.wakeMinute)) {
            guard night.phase == .idle || night.phase == .morning else { return }
            await night.refreshCalendar()
        }
        .task { await night.refreshFromHealthIfSynced(player: player) }
    }

    private var startButton: some View {
        Button {
            if overnight {
                night.startNight(player: player)
            } else {
                night.startNap(kind: night.selectedPlanKind, minutes: nap.minutes(for: night),
                               headphoneOnly: nap.headphonesOnly, player: player)
            }
        } label: {
            Label(overnight ? "Start Night" : "Start \(night.selectedPlanKind.title)",
                  systemImage: night.selectedPlanKind.systemImage)
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(.glassProminent)
        .disabled(overnight && night.criticalWakeTonight && night.headphoneOnlyWake)
    }

    @ViewBuilder
    private func planRows(now: Date) -> some View {
        Button(action: edit) {
            SjelRow(overnight ? "Wake time" : night.selectedPlanKind.title,
                    detail: overnight
                        ? "Latest \(night.previewPlan(now: now).windowEnd.formatted(date: .omitted, time: .shortened)), \(night.windowMinutes) min window"
                        : "\(nap.minutes(for: night)) min",
                    systemImage: "clock") {
                Image(systemName: "chevron.right").foregroundStyle(SjelText.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Edit wake time, alarm, nap and sound")
        .accessibilityIdentifier("soundscape.sleep.edit")
        Divider()
        SjelRow(night.sound.title, detail: "Night sound", systemImage: night.sound.systemImage) {
            Button(previews ? "Stop" : "Preview") {
                if previews {
                    player.pause()
                } else {
                    night.sound.apply(to: player)
                    player.play()
                }
            }
            .buttonStyle(.glass)
            .accessibilityLabel(previews ? "Stop sound preview" : "Preview sleep sound")
            .accessibilityIdentifier("soundscape.sleep.preview")
        }
        if overnight {
            Divider()
            Toggle(isOn: $night.criticalWakeTonight) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Critical Wake Tonight").font(.headline)
                    Text("The alarm starts before the deadline, in any sleep phase.")
                        .font(.subheadline).foregroundStyle(SjelText.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            if night.criticalWakeTonight && night.backupAlarm == nil {
                Label("No system alarm on this device. Set a separate iPhone Clock alarm.", systemImage: "alarm")
                    .font(.subheadline).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private func calendarRow(now: Date) -> some View {
        if night.checkingCalendar {
            Label("Checking calendar…", systemImage: "calendar")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if let event = night.movingEvent(now: now) {
            Label {
                Text("\(event.title) at \(event.start.formatted(date: .omitted, time: .shortened)) · up by \(night.windowEnd(after: now).formatted(date: .omitted, time: .shortened))")
            } icon: {
                Image(systemName: "calendar")
            }
            .font(.caption)
            .foregroundStyle(dawnAccent)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
        if night.useCalendar, !night.checkingCalendar, let status = night.calendarStatus {
            Label(status, systemImage: "calendar.badge.exclamationmark")
                .font(.subheadline)
                .foregroundStyle(.orange)
        }
    }
}

/// The wake time first, then how sure it is.
private struct WakeTime: View {
    let night: SleepCycleController
    let nap: NapOptions
    let now: Date

    var body: some View {
        if night.selectedPlanKind == .overnight {
            let plan = night.previewPlan(now: now)
            let start = clock(plan.windowStart), end = clock(plan.windowEnd)
            time(plan.fixedStart == nil ? "Wake up around" : "Wake up by",
                 clock(plan.fixedStart == nil ? plan.target : plan.windowEnd),
                 plan.fixedStart == nil ? "Between \(start) and \(end), at the end of a sleep cycle" : "First alarm at \(start)")
            if !night.headphoneOnlyWake, night.backupAlarm != nil {
                Label("Backup alarm at \(end)", systemImage: "alarm").font(.subheadline)
            }
            if let connected = night.watchConnected {
                Label(connected ? "Watch connected" : "iPhone only, no Watch with Sjel", systemImage: connected ? "applewatch" : "applewatch.slash")
                    .font(.subheadline)
            }
        } else {
            let minutes = nap.minutes(for: night)
            let plan = NapPlan.make(start: now, kind: night.selectedPlanKind, profile: night.profile, durationMinutes: minutes)
            time("Wake up by", clock(plan.windowEnd), "\(night.selectedPlanKind.title), \(minutes) min")
        }
    }

    private func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    private func time(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: SjelSpacing.xs) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(SjelText.secondary)
            Text(value).font(.largeTitle.weight(.bold)).monospacedDigit()
            Text(detail).font(.subheadline).foregroundStyle(SjelText.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct WakeSummary: View {
    let plan: WakePlan

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(plan.fixedStart == nil ? "Wake window" : "First alarm → wake by")
                .font(.subheadline).foregroundStyle(.secondary)
            Text("\(plan.windowStart.formatted(date: .omitted, time: .shortened)) – \(plan.windowEnd.formatted(date: .omitted, time: .shortened))")
                .font(.title2.weight(.medium)).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WakeRouteStatus: View {
    let player: SoundscapePlayer
    let night: SleepCycleController
    let nap: NapOptions

    var body: some View {
        let overnight = night.selectedPlanKind == .overnight
        if night.headphoneOnlyWake || (!overnight && nap.headphonesOnly) {
            let connected = player.routeStatus.isHeadphones
            Label(connected ? "Headphones only · \(player.routeStatus.outputName)" : "No headphones. The speaker will stay silent.",
                  systemImage: connected ? "headphones" : "speaker.slash")
                .font(.subheadline)
                .foregroundStyle(connected ? Color.secondary : .orange)
            if overnight && night.criticalWakeTonight {
                Label("Turn off headphones-only wake before starting Critical Wake.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(.orange)
            }
        }
    }
}

struct SleepSettings: View {
    @Bindable var player: SoundscapePlayer
    @Bindable var night: SleepCycleController
    @Binding var nap: NapOptions
    @State private var showingHistory = false
    @State private var newAlarmPresetName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SettingsGroup("Session") {
                Picker("Plan", selection: $night.selectedPlanKind) {
                    ForEach(SleepSessionKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("soundscape.sleep.kind")
                if night.selectedPlanKind.isNap {
                    napControls
                } else {
                    wakeTime
                }
                WakeRouteStatus(player: player, night: night, nap: nap)
            }
            if night.selectedPlanKind == .overnight {
                SettingsGroup("Wake settings") {
                    Toggle("Earlier for my first event", isOn: $night.useCalendar)
                    if night.useCalendar {
                        Stepper("Ready in \(night.readyMinutes) min, travel included",
                                value: $night.readyMinutes, in: 15...180, step: 15)
                    }
                    Toggle("Headphones only (no speaker)", isOn: $night.headphoneOnlyWake)
                    #if os(iOS)
                    DawnLightPicker()
                    #endif
                }
                SettingsGroup("Alarm presets") {
                    presets
                }
            }
            SettingsGroup("Night sound") {
                Picker("Sound", selection: Binding(
                    get: { night.sound },
                    set: { sound in
                        night.sound = sound
                        // Another sound keeps playing until the night or the preview starts.
                        if player.mode.anchor == .sleep { sound.apply(to: player) }
                    }
                )) {
                    ForEach(NightSound.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                if night.selectedPlanKind.isNap {
                    SoundscapeParamSlider(title: "Night volume", value: $night.nightLevel,
                                          tint: nightAccent, range: 0.08...0.80)
                }
            }
            if night.selectedPlanKind == .overnight {
                SettingsGroup("Sleep timing") {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        VStack(alignment: .leading, spacing: 12) {
                            let plan = night.previewPlan(now: context.date)
                            if plan.fixedStart == nil { cycleHint(plan) }
                            timingOptions(now: context.date)
                        }
                    }
                    footer
                }
            }
        }
        .sheet(isPresented: $showingHistory) { SleepHistorySheet(night: night) }
    }

    @ViewBuilder private var napControls: some View {
        if night.selectedPlanKind == .cycleNap {
            SettingsPicker(title: "Sleep cycles", value: $nap.cycles) {
                ForEach(1...3, id: \.self) { Text("\($0)").tag($0) }
            }
        } else {
            Picker("Duration", selection: Binding(
                get: { nap.minutes(for: night) },
                set: { night.napMinutes = $0 }
            )) {
                ForEach(night.selectedPlanKind.minuteChoices(including: nap.minutes(for: night)), id: \.self) {
                    Text("\($0) min").tag($0)
                }
            }
            .pickerStyle(.menu)
        }
        let minutes = nap.minutes(for: night)
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let plan = NapPlan.make(start: context.date, kind: night.selectedPlanKind,
                                    profile: night.profile, durationMinutes: minutes)
            WakeSummary(plan: plan)
        }
        if night.headphoneOnlyWake {
            Text("Your overnight headphones-only setting also applies to naps.")
                .font(.subheadline).foregroundStyle(.secondary)
        } else {
            Toggle("Headphones only for this nap", isOn: $nap.headphonesOnly)
        }
    }

    private var wakeTime: some View {
        let binding = Binding<Date>(
            get: { Calendar.current.date(bySettingHour: night.wakeHour, minute: night.wakeMinute, second: 0, of: Date()) ?? Date() },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                night.wakeHour = parts.hour ?? 7
                night.wakeMinute = parts.minute ?? 0
            }
        )
        return VStack(alignment: .leading, spacing: 12) {
            Text("Latest wake time").font(.subheadline)
            DatePicker("Latest wake time", selection: binding, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.compact)
                .accessibilityIdentifier("soundscape.sleep.deadline")
            Toggle("Critical Wake Tonight", isOn: $night.criticalWakeTonight)
            if night.criticalWakeTonight {
                Text("The first alarm starts \(SleepCycleController.criticalWakeWindowMinutes) minutes before the deadline, regardless of your sleep cycle.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                SettingsPicker(title: "Wake window", value: $night.windowMinutes) {
                    ForEach([20, 30, 45], id: \.self) { Text("\($0) min").tag($0) }
                }
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                WakeSummary(plan: night.previewPlan(now: context.date))
            }
        }
    }

    @ViewBuilder private var presets: some View {
        ForEach(night.alarmPresets) { preset in
            HStack {
                Button {
                    night.applyAlarmPreset(preset)
                } label: {
                    VStack(alignment: .leading) {
                        Text(preset.name)
                        Text("\(preset.timeString) · \(preset.windowMinutes) min")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                if preset.headphoneOnlyWake { Image(systemName: "headphones").accessibilityLabel("Headphones only") }
                if preset.hour == night.wakeHour && preset.minute == night.wakeMinute &&
                    preset.windowMinutes == night.windowMinutes && preset.headphoneOnlyWake == night.headphoneOnlyWake {
                    Image(systemName: "checkmark").foregroundStyle(nightAccent)
                }
                Menu {
                    Button("Delete preset", role: .destructive) { night.deleteAlarmPreset(preset) }
                } label: {
                    Label("Options for \(preset.name)", systemImage: "ellipsis.circle")
                }
                .labelStyle(.iconOnly)
                .fixedSize()
            }
        }
        Divider()
        TextField("Alarm preset name", text: $newAlarmPresetName).textFieldStyle(.roundedBorder)
        Button("Save alarm preset") {
            night.saveCurrentAsAlarmPreset(name: newAlarmPresetName)
            newAlarmPresetName = ""
        }
        .disabled(newAlarmPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @ViewBuilder private func timingOptions(now: Date) -> some View {
        Menu("Choose a cycle end") {
            ForEach(night.optimalWakeOptions(from: now), id: \.cycles) { option in
                Button("\(option.wakeAt.formatted(date: .omitted, time: .shortened)) · \(option.cycles) cycles") {
                    night.setWakeTime(to: option.wakeAt)
                }
            }
        }
        let options = night.bedtimes(now: now)
        if !options.isEmpty {
            Menu("Set bedtime reminder") {
                ForEach(options, id: \.cycles) { option in
                    Button("In bed by \(option.bedtime.formatted(date: .omitted, time: .shortened)) · \(option.cycles) cycles") {
                        Task { await night.scheduleBedtimeReminder(for: option.bedtime, cycles: option.cycles) }
                    }
                }
            }
        }
        if let date = night.bedtimeReminderDate {
            Text("Wind-down reminder at \(date.formatted(date: .omitted, time: .shortened))")
            Button("Clear reminder") { night.cancelBedtimeReminder() }
        }
    }

    private func cycleHint(_ plan: WakePlan) -> some View {
        HStack(spacing: 12) {
            CycleTimeline(plan: plan, start: Date(), now: Date(), compact: true)
                .frame(height: 26)
            VStack(alignment: .trailing, spacing: 1) {
                if let cycle = plan.targetCycle {
                    Text(plan.target.formatted(date: .omitted, time: .shortened))
                        .font(.headline.monospacedDigit())
                    Text("end of cycle \(cycle)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("No cycle end")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(dawnAccent)
                    Text("in this window")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 86, alignment: .trailing)
        }
        .padding(10)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: SjelRadius.inset, style: .continuous))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: night.profile.isPersonal ? "waveform.path.ecg" : "clock")
                .font(.caption)
                .foregroundStyle(nightAccent)
            VStack(alignment: .leading, spacing: 1) {
                Text(night.profile.isPersonal
                     ? "Your cycle \(Int(night.profile.cycleMinutes.rounded())) min · asleep in \(Int(night.profile.latencyMinutes.rounded())) min"
                     : "90-minute cycles until Apple Health is synced")
                    .font(.caption)
                if let status = night.healthStatus {
                    Text(status).font(.caption2).foregroundStyle(.secondary)
                } else if let share = night.freshShare {
                    Text("Fresh on \(share.fresh) of \(share.rated) rated mornings\(night.allowEarlyWake ? "" : " · early wake off")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if let last = night.lastNight, let wake = last.wake {
                    Text("Last night: up at \(wake.formatted(date: .omitted, time: .shortened))\(last.cycles.map { String(format: " · %.1f cycles", $0) } ?? "")\(last.stageAtWake.map { " · Watch: \($0.rawValue)" } ?? "")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !night.history.isEmpty || night.hasSleepCycleArchive {
                Button {
                    showingHistory = true
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.callout)
                        .padding(8)
                        .background(.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sleep history")
            }
            Button {
                Task { await night.refreshFromHealth(player: player) }
            } label: {
                Image(systemName: "heart.text.square")
                    .font(.callout)
                    .padding(8)
                    .background(.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sync Apple Health")
        }
    }
}
