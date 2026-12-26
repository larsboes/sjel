import SoundscapeKit
import SwiftUI
#if os(iOS)
import AVFoundation
#endif

// MARK: - Night

/// Full-screen night: a quiet sky while I sleep, a sunrise while the alarm rings, and the morning
/// summary after.
struct NightControlsView: View {
    @Bindable var player: SoundscapePlayer
    @Bindable var night: SleepCycleController
    @Binding var alwaysOn: Bool
    var onDim: () -> Void
    @State private var holdProgress: CGFloat = 0
    @State private var pulse = false
    @State private var haloBreath = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var animates: Bool { scenePhase == .active && !reduceMotion && night.phase != .morning }
    /// Keep breathing halo active only during wind-down and waking; idle/asleep overnight stays static.
    private var animatesHalo: Bool { animates && (night.phase == .windDown || night.phase == .waking) }
    /// Nobody watches the sky during the night, so it then draws once a second.
    private var skyFrameInterval: TimeInterval { night.phase == .asleep ? 1 : 0.1 }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let tickInterval: TimeInterval = (night.phase == .waking || night.activeKind.isNap) ? 1 : 15
            ZStack {
                if night.phase == .morning, let record = night.lastNight {
                    NightSky(dawn: 1.0, paused: true)
                        .ignoresSafeArea()
                    MorningSummary(record: record, onRate: { night.rate($0) }) {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.5)) { night.dismissMorning() }
                    }
                    .padding(22)
                    .frame(maxWidth: isLandscape ? 580 : .infinity)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    TimelineView(.periodic(from: .now, by: tickInterval)) { context in
                        let now = context.date
                        let drift = burnInDrift(now: now)
                        ZStack {
                            NightSky(dawn: dawnProgress(now), paused: false, frameInterval: skyFrameInterval)
                                .ignoresSafeArea()
                            if isLandscape {
                                landscapeContent(now: now, size: geo.size)
                                    .offset(drift)
                            } else {
                                nightContent(now: now)
                                    .offset(drift)
                            }
                        }
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: night.phase)
        .onChange(of: animatesHalo, initial: true) { _, enabled in
            withAnimation(enabled ? .easeInOut(duration: 5).repeatForever(autoreverses: true) : nil) {
                haloBreath = enabled
            }
        }
    }

    private func burnInDrift(now: Date) -> CGSize {
        guard alwaysOn, animates, night.phase != .waking else { return .zero }
        let t = now.timeIntervalSinceReferenceDate
        return CGSize(width: sin(t / 38.0) * 6.0, height: cos(t / 53.0) * 4.0)
    }

    private func dawnProgress(_ now: Date) -> Double {
        switch night.phase {
        case .waking:
            guard let start = night.wakeStarted else { return 1 }
            return min(1, now.timeIntervalSince(start) / SleepCycleController.dawnSeconds)
        case .morning: return 1
        default: return 0
        }
    }

    private func wakePlanCaption(_ plan: WakePlan) -> String {
        let start = plan.windowStart.formatted(date: .omitted, time: .shortened)
        let end = plan.windowEnd.formatted(date: .omitted, time: .shortened)
        return plan.fixedStart == nil ? "Wake window \(start) – \(end)" : "First alarm \(start) · wake by \(end)"
    }

    private func landscapeContent(now: Date, size: CGSize) -> some View {
        let clockSize = min(116, max(72, size.height * 0.28))
        return HStack(spacing: 32) {
            VStack(alignment: .leading, spacing: 14) {
                statusBadge(now: now)

                ZStack(alignment: .leading) {
                    let haloColor = night.phase == .waking ? dawnAccent : nightAccent
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [haloColor.opacity(haloBreath ? 0.18 : 0.08), .clear],
                                center: .center,
                                startRadius: 0,
                                endRadius: clockSize * 1.15
                            )
                        )
                        .frame(width: clockSize * 2.3, height: clockSize * 2.3)
                        .offset(x: -16)

                    Text(now.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: clockSize, weight: .thin, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(night.phase == .waking ? 1 : 0.88))
                        .contentTransition(.numericText())
                }

                if let plan = night.plan {
                    Text(wakePlanCaption(plan))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.78))
                }

                statusPills
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 16) {
                if night.phase == .waking {
                    if let stage = escalationSubtitle(now: now) {
                        Text(stage)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(dawnAccent.opacity(0.92))
                            .multilineTextAlignment(.center)
                    }
                    stopButton(diameter: min(148, size.height * 0.42))
                } else {
                    if let plan = night.plan {
                        NightCycleRing(plan: plan, start: night.bedtime ?? now, now: now, breath: haloBreath)
                            .frame(width: min(148, size.height * 0.38), height: min(148, size.height * 0.38))
                    }
                    HStack(spacing: 10) {
                        alwaysOnPill
                        dimPill
                    }
                    HStack(spacing: 10) {
                        Image(systemName: "speaker.fill").font(.caption2).accessibilityHidden(true)
                        Slider(value: $night.nightLevel, in: 0.08...0.8)
                            .tint(nightAccent.opacity(0.8))
                        Image(systemName: "speaker.wave.2.fill").font(.caption2).accessibilityHidden(true)
                    }
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: 220)
                    .accessibilityLabel("Night volume")
                    holdToEndButton(compact: true)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 20)
    }

    private func nightContent(now: Date) -> some View {
        VStack(spacing: 18) {
            statusBadge(now: now)
                .padding(.top, 36)

            ZStack {
                let haloColor = night.phase == .waking ? dawnAccent : nightAccent
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [haloColor.opacity(haloBreath ? 0.16 : 0.07), .clear],
                            center: .center,
                            startRadius: 0,
                            endRadius: 125
                        )
                    )
                    .frame(width: 250, height: 250)
                Text(now.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 84, weight: .thin, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(night.phase == .waking ? 1 : 0.84))
                    .contentTransition(.numericText())
            }

            if let plan = night.plan {
                VStack(spacing: 6) {
                    Text(wakePlanCaption(plan))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                    if let cycle = plan.targetCycle, night.phase != .waking {
                        Text("Aiming for \(plan.target.formatted(date: .omitted, time: .shortened)), the end of cycle \(cycle)")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.5))
                    }
                }
                CycleTimeline(plan: plan, start: night.bedtime ?? now, now: now, compact: false)
                    .frame(height: 44)
                    .padding(.horizontal, 28)
                    .opacity(night.phase == .waking ? 0.4 : 1)
            }

            statusPills

            Spacer()

            if night.phase == .windDown {
                Text("Breathe with the glow")
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.4))
                    .transition(.opacity)
            }

            if night.phase == .waking {
                if let stage = escalationSubtitle(now: now) {
                    Text(stage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(dawnAccent.opacity(0.92))
                }
                stopButton(diameter: 168)
                    .padding(.bottom, 40)
            } else {
                nightControls
            }
        }
        .padding(.bottom, 30)
    }

    private func statusBadge(now: Date) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(night.phase == .waking ? dawnAccent : nightAccent)
                .frame(width: 6, height: 6)
                .scaleEffect(haloBreath ? 1.25 : 0.85)
                .opacity(haloBreath ? 0.95 : 0.45)
            Text(statusTitle(now: now).uppercased())
                .font(.caption.weight(.semibold))
                .tracking(2)
                .foregroundStyle(.white.opacity(0.65))
                .contentTransition(.opacity)
        }
    }

    private var quietHealthySummary: String? {
        var parts: [String] = []
        if night.effectiveHeadphoneOnlyWake && !night.wakeGuardBlocked && player.routeStatus.isHeadphones {
            parts.append("Headphones · \(player.routeStatus.outputName)")
        }
        #if os(iOS)
        if night.activeKind == .overnight && night.phase != .waking && night.watchAlarmArmed {
            parts.append("Wrist alarm armed")
        }
        #endif
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var statusPills: some View {
        VStack(spacing: 6) {
            if !night.effectiveHeadphoneOnlyWake { systemAlarmStatus }
            if night.activeKind == .overnight, night.useCalendar {
                if night.checkingCalendar {
                    Label("Checking calendar · times may change", systemImage: "calendar")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if let warning = night.calendarStatus {
                    Label(warning, systemImage: "calendar.badge.exclamationmark")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            if night.effectiveHeadphoneOnlyWake && (night.wakeGuardBlocked || !player.routeStatus.isHeadphones) {
                Label(
                    night.wakeGuardBlocked
                        ? "Speaker blocked — headphones disconnected (Watch/haptics only)"
                        : "Headphones only · speaker armed to block",
                    systemImage: "speaker.slash"
                )
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.orange.opacity(0.14), in: Capsule())
            }

            #if os(iOS)
            if night.activeKind == .overnight && night.phase != .waking && !night.watchAlarmArmed {
                Label("Watch unconfirmed · open Sjel on Watch", systemImage: "iphone")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.orange.opacity(0.12), in: Capsule())
            }
            #endif

            if let quietHealthySummary {
                Text(quietHealthySummary)
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    @ViewBuilder private var systemAlarmStatus: some View {
        if let error = night.backupError {
            Label("System alarm not updated: \(error)", systemImage: "exclamationmark.triangle")
                .font(.caption2)
                .foregroundStyle(.orange)
            if let kept = night.confirmedBackup {
                Text("Previous system alarm kept: \(systemAlarmTimes(kept))")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        } else if night.armingBackup {
            Label("Setting system alarm…", systemImage: "alarm")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if let schedule = night.confirmedBackup {
            Label("System alarm confirmed: \(systemAlarmTimes(schedule))", systemImage: "checkmark.circle")
                .font(.caption2)
                .foregroundStyle(.green)
        } else if night.plan?.fixedStart != nil {
            Label("No system alarm on this device", systemImage: "exclamationmark.triangle")
                .font(.caption2)
                .foregroundStyle(.orange)
        }
    }

    private func systemAlarmTimes(_ schedule: SleepBackupSchedule) -> String {
        let dates = [schedule.first] + [schedule.followUp].compactMap { $0 }
        return dates.map { $0.formatted(date: .omitted, time: .shortened) }.joined(separator: " · ")
    }

    private var alwaysOnPill: some View {
        Button {
            alwaysOn.toggle()
        } label: {
            Label(alwaysOn ? "Always On" : "Auto-Lock", systemImage: alwaysOn ? "sun.min.fill" : "moon.zzz")
                .font(.caption.weight(.medium))
                .foregroundStyle(alwaysOn ? nightAccent : .white.opacity(0.72))
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(.white.opacity(alwaysOn ? 0.14 : 0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private var dimPill: some View {
        Button(action: onDim) {
            Label("Hide Controls", systemImage: "circle.lefthalf.filled")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.horizontal, 12)
                .frame(minHeight: 36)
                .background(.white.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func escalationSubtitle(now: Date) -> String? {
        guard let start = night.wakeStarted else { return nil }
        if night.plan?.fixedStart != nil { return "Critical wake" }
        let elapsed = max(0, now.timeIntervalSince(start))
        let stage = night.escalationStage(elapsed: elapsed)
        let routeLabel = night.wakeGuardBlocked ? "Phone + Watch vibrating" : "Sound + Phone + Watch"
        return "Stage \(stage) of 4 · \(routeLabel)"
    }

    private func statusTitle(now: Date) -> String {
        switch night.phase {
        case .windDown: return "Winding down"
        case .asleep:
            guard let plan = night.plan, now > plan.onset else { return "Falling asleep" }
            let cycle = Int(now.timeIntervalSince(plan.onset) / (plan.cycleMinutes * 60)) + 1
            return night.movement?.restless == true ? "Cycle \(cycle) · light sleep" : "Cycle \(cycle)"
        case .waking: return night.wakeReason?.label ?? "Good morning"
        case .idle, .morning: return ""
        }
    }

    private func stopButton(diameter: CGFloat) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.6)) { night.stop(player: player) }
        } label: {
            VStack(spacing: 8) {
                Image(systemName: "sun.max.fill")
                    .font(.system(size: diameter * 0.22, weight: .light))
                Text("I'm up")
                    .font(.title3.weight(.semibold))
            }
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(dawnAccent.opacity(0.35)))
            .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1.5))
            .scaleEffect(pulse ? 1.06 : 0.97)
            .shadow(color: dawnAccent.opacity(0.6), radius: pulse ? 34 : 14)
        }
        .buttonStyle(.plain)
        .onChange(of: animates, initial: true) { _, enabled in
            withAnimation(enabled ? .easeInOut(duration: 1.6).repeatForever(autoreverses: true) : nil) {
                pulse = enabled
            }
        }
        .onDisappear { pulse = false }
        .accessibilityLabel("Stop the alarm")
    }

    private var nightControls: some View {
        VStack(spacing: 18) {
            HStack(spacing: 10) {
                alwaysOnPill
                dimPill
            }

            HStack(spacing: 12) {
                Image(systemName: "speaker.fill").font(.caption)
                Slider(value: $night.nightLevel, in: 0.08...0.8)
                    .tint(nightAccent.opacity(0.8))
                Image(systemName: "speaker.wave.2.fill").font(.caption)
            }
            .foregroundStyle(.white.opacity(0.45))
            .padding(.horizontal, 48)
            .accessibilityLabel("Night volume")

            holdToEndButton(compact: false)
        }
    }

    private func holdToEndButton(compact: Bool) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.14), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: holdProgress)
                    .stroke(nightAccent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: "xmark")
                    .font(compact ? .body.weight(.light) : .title3.weight(.light))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .frame(width: compact ? 52 : 64, height: compact ? 52 : 64)
            .contentShape(Circle())
            .onLongPressGesture(minimumDuration: 1.2) {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.6)) { night.stop(player: player) }
            } onPressingChanged: { pressing in
                withAnimation(reduceMotion ? nil : (pressing ? .linear(duration: 1.2) : .easeOut(duration: 0.25))) {
                    holdProgress = pressing ? 1 : 0
                }
            }
            .accessibilityLabel("End the night")
            .accessibilityHint("Hold to end the night, or activate with VoiceOver")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.6)) { night.stop(player: player) }
            }
            Text("Hold to end the night")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.68))
        }
    }
}

// MARK: - Pieces

/// The night on one line: cycle ends as ticks, the wake window shaded, the target lit, now as a dot.
struct CycleTimeline: View {
    let plan: WakePlan
    let start: Date
    let now: Date
    let compact: Bool

    var body: some View {
        Canvas { context, size in
            let from = min(start, plan.onset).timeIntervalSinceReferenceDate
            let to = plan.windowEnd.timeIntervalSinceReferenceDate
            let span = max(1, to - from)
            func x(_ date: Date) -> CGFloat {
                CGFloat((date.timeIntervalSinceReferenceDate - from) / span) * size.width
            }
            let mid = size.height / 2

            var track = Path()
            track.move(to: CGPoint(x: 0, y: mid))
            track.addLine(to: CGPoint(x: size.width, y: mid))
            context.stroke(track, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 2, lineCap: .round))

            let windowRect = CGRect(x: x(plan.windowStart), y: mid - 7, width: x(plan.windowEnd) - x(plan.windowStart), height: 14)
            context.fill(Path(roundedRect: windowRect, cornerRadius: 7), with: .color(dawnAccent.opacity(0.28)))

            for end in plan.cycleEnds {
                let px = x(end)
                var tick = Path()
                tick.move(to: CGPoint(x: px, y: mid - 5))
                tick.addLine(to: CGPoint(x: px, y: mid + 5))
                context.stroke(tick, with: .color(.white.opacity(0.45)), lineWidth: 1.2)
            }

            let tx = x(plan.target)
            context.fill(Path(ellipseIn: CGRect(x: tx - 9, y: mid - 9, width: 18, height: 18)),
                         with: .color(dawnAccent.opacity(0.25)))
            context.fill(Path(ellipseIn: CGRect(x: tx - 4, y: mid - 4, width: 8, height: 8)), with: .color(dawnAccent))

            if !compact {
                let nx = min(max(x(now), 0), size.width)
                context.fill(Path(ellipseIn: CGRect(x: nx - 5, y: mid - 5, width: 10, height: 10)), with: .color(.white))
                for (index, end) in plan.cycleEnds.enumerated() {
                    context.draw(Text("\(index + 1)").font(.system(size: 9)).foregroundStyle(.white.opacity(0.4)),
                                 at: CGPoint(x: x(end), y: mid + 15))
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Sleep cycles until the wake window")
    }
}

/// Circular sleep-cycle ring for the sideways Always-On bedside display.
struct NightCycleRing: View {
    let plan: WakePlan
    let start: Date
    let now: Date
    let breath: Bool

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) * 0.42
            let from = min(start, plan.onset).timeIntervalSinceReferenceDate
            let to = plan.windowEnd.timeIntervalSinceReferenceDate
            let span = max(1, to - from)

            func angle(for date: Date) -> Angle {
                let f = min(max((date.timeIntervalSinceReferenceDate - from) / span, 0), 1)
                return .degrees(-90 + f * 360)
            }

            func point(at angle: Angle, r: CGFloat = radius) -> CGPoint {
                let rad = CGFloat(angle.radians)
                return CGPoint(x: center.x + cos(rad) * r, y: center.y + sin(rad) * r)
            }

            // Base track
            var track = Path()
            track.addArc(center: center, radius: radius, startAngle: .degrees(-90), endAngle: .degrees(270), clockwise: false)
            context.stroke(track, with: .color(.white.opacity(0.12)), style: StrokeStyle(lineWidth: 5, lineCap: .round))

            // Wake window arc
            let winStart = angle(for: plan.windowStart)
            let winEnd = angle(for: plan.windowEnd)
            var windowArc = Path()
            windowArc.addArc(center: center, radius: radius, startAngle: winStart, endAngle: winEnd, clockwise: false)
            context.stroke(windowArc, with: .color(dawnAccent.opacity(0.35)), style: StrokeStyle(lineWidth: 7, lineCap: .round))

            // Elapsed progress arc
            let nowAngle = angle(for: now)
            var progressArc = Path()
            progressArc.addArc(center: center, radius: radius, startAngle: .degrees(-90), endAngle: nowAngle, clockwise: false)
            context.stroke(progressArc, with: .color(nightAccent.opacity(0.75)), style: StrokeStyle(lineWidth: 5, lineCap: .round))

            // Cycle end ticks
            for end in plan.cycleEnds {
                let a = angle(for: end)
                let p1 = point(at: a, r: radius - 5)
                let p2 = point(at: a, r: radius + 5)
                var tick = Path()
                tick.move(to: p1)
                tick.addLine(to: p2)
                context.stroke(tick, with: .color(.white.opacity(0.45)), lineWidth: 1.5)
            }

            // Target dot
            let tp = point(at: angle(for: plan.target))
            context.fill(Path(ellipseIn: CGRect(x: tp.x - 7, y: tp.y - 7, width: 14, height: 14)), with: .color(dawnAccent.opacity(0.28)))
            context.fill(Path(ellipseIn: CGRect(x: tp.x - 3.5, y: tp.y - 3.5, width: 7, height: 7)), with: .color(dawnAccent))

            // Current position dot
            let np = point(at: nowAngle)
            context.fill(Path(ellipseIn: CGRect(x: np.x - 5, y: np.y - 5, width: 10, height: 10)), with: .color(.white))
        }
        .overlay {
            VStack(spacing: 2) {
                if let cycle = plan.targetCycle {
                    Text("CYCLE \(cycle)")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(1.4)
                        .foregroundStyle(.white.opacity(0.45))
                }
                Text(plan.target.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 20, weight: .light, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(dawnAccent.opacity(breath ? 0.95 : 0.72))
            }
        }
    }
}

/// Night sky with gently drifting stars, subtle aurora ribbons, and a slow breathing glow; `dawn` 0...1 turns it into a sunrise.
struct NightSky: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let dawn: Double
    var paused: Bool = false
    var frameInterval: TimeInterval = 0.1

    var body: some View {
        // The sky changes over seconds, so 10 fps looks smooth and draws a third of the frames 30 fps would.
        let isPaused = paused || scenePhase != .active || reduceMotion
        TimelineView(.animation(minimumInterval: frameInterval, paused: isPaused)) { timeline in
            let t = isPaused ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size)
                context.fill(Path(rect), with: .linearGradient(
                    Gradient(colors: [Color(red: 0.015, green: 0.015, blue: 0.045),
                                      Color(red: 0.04, green: 0.05, blue: 0.13),
                                      Color(red: 0.07, green: 0.07, blue: 0.19)]),
                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                if dawn > 0 {
                    context.opacity = dawn
                    context.fill(Path(rect), with: .linearGradient(
                        Gradient(colors: [Color(red: 0.16, green: 0.15, blue: 0.34),
                                          Color(red: 0.55, green: 0.30, blue: 0.42),
                                          Color(red: 0.98, green: 0.62, blue: 0.36)]),
                        startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                    context.opacity = 1
                }

                // Subtle breathing aurora ribbon
                let breath = 0.5 + 0.5 * sin(t * 2 * .pi / 10)
                let ribbonColor = dawn > 0 ? dawnAccent : nightAccent
                for band in 0..<2 {
                    let phase = t * (0.04 + Double(band) * 0.025) + Double(band) * 1.8
                    let baseY = size.height * (0.38 + Double(band) * 0.16 - 0.12 * dawn)
                    var wave = Path()
                    wave.move(to: CGPoint(x: 0, y: baseY))
                    let steps = 16
                    for s in 1...steps {
                        let fx = CGFloat(s) / CGFloat(steps)
                        let x = fx * size.width
                        let y = baseY + sin(Double(fx) * 3.4 + phase) * size.height * 0.06
                        wave.addLine(to: CGPoint(x: x, y: y))
                    }
                    wave.addLine(to: CGPoint(x: size.width, y: size.height))
                    wave.addLine(to: CGPoint(x: 0, y: size.height))
                    wave.closeSubpath()
                    let bandAlpha = 0.045 + 0.03 * breath + 0.07 * dawn
                    context.fill(wave, with: .linearGradient(
                        Gradient(colors: [ribbonColor.opacity(bandAlpha), .clear]),
                        startPoint: CGPoint(x: size.width * 0.5, y: baseY - size.height * 0.08),
                        endPoint: CGPoint(x: size.width * 0.5, y: baseY + size.height * 0.35)))
                }

                // Stars: gentle slow drift + twinkle, fading out as the sun comes up.
                for i in 0..<80 {
                    let seed = Double(i) * 12.9898
                    let px = (sin(seed) * 43758.5453).truncatingRemainder(dividingBy: 1)
                    let py = (sin(seed * 1.7) * 24634.6345).truncatingRemainder(dividingBy: 1)
                    let driftX = sin(t * 0.022 + seed) * 5.0
                    let driftY = cos(t * 0.017 + seed) * 3.5
                    let point = CGPoint(x: abs(px) * size.width + driftX, y: abs(py) * size.height * 0.78 + driftY)
                    let twinkle = 0.22 + 0.38 * (0.5 + 0.5 * sin(t * (0.4 + Double(i % 7) * 0.13) + seed))
                    let radius = CGFloat(0.6 + Double(i % 3) * 0.45)
                    context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
                                 with: .color(.white.opacity(twinkle * (1 - dawn))))
                }

                // Rare, subtle shooting star every ~34s at night
                if dawn < 0.2 {
                    let cycle = t.truncatingRemainder(dividingBy: 34.0)
                    if cycle < 1.2 {
                        let p = cycle / 1.2
                        let sx = size.width * (0.18 + 0.45 * p)
                        let sy = size.height * (0.14 + 0.18 * p)
                        let tail = CGPoint(x: sx - 42, y: sy - 16)
                        var streak = Path()
                        streak.move(to: tail)
                        streak.addLine(to: CGPoint(x: sx, y: sy))
                        let alpha = sin(p * .pi) * 0.32 * (1 - dawn)
                        context.stroke(streak, with: .linearGradient(
                            Gradient(colors: [.clear, .white.opacity(alpha)]),
                            startPoint: tail, endPoint: CGPoint(x: sx, y: sy)), lineWidth: 1.2)
                    }
                }

                // Glow: breathes at six breaths a minute at night, rises as the sun at dawn.
                let r = min(size.width, size.height) * (0.34 + 0.04 * breath + 0.18 * dawn)
                let cy = size.height * (0.92 - 0.22 * dawn)
                let center = CGPoint(x: size.width / 2, y: cy)
                let glow = dawn > 0 ? dawnAccent : nightAccent
                context.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                             with: .radialGradient(Gradient(colors: [glow.opacity(0.28 + 0.10 * breath + 0.3 * dawn), .clear]),
                                                   center: center, startRadius: 0, endRadius: r))
            }
        }
    }
}

#if os(iOS)
struct AlarmOutputNotesView: View {
    let player: SoundscapePlayer
    let night: SleepCycleController
    @State private var volume: Float = AVAudioSession.sharedInstance().outputVolume
    @State private var observation: NSKeyValueObservation?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if volume < 0.5 {
                Label("Media volume is \(Int((volume * 100).rounded())) %. The soft alarm can't be louder than that.", systemImage: "speaker.wave.1")
            }
            if player.routeStatus.isHeadphones && !night.effectiveHeadphoneOnlyWake {
                Label("The alarm will play in \(player.routeStatus.outputName), not on the speaker.", systemImage: "headphones")
            }
        }
        .font(.caption)
        .foregroundStyle(.orange)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            let session = AVAudioSession.sharedInstance()
            volume = session.outputVolume
            observation = session.observe(\.outputVolume, options: [.new]) { _, change in
                guard let next = change.newValue else { return }
                Task { @MainActor in volume = next }
            }
        }
        .onDisappear {
            observation?.invalidate()
            observation = nil
        }
    }
}
#endif
