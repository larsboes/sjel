import SoundscapeKit
import SwiftUI

struct CoastalControls: View {
    @Bindable var player: SoundscapePlayer
    @State private var comparing = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Toggle("Coastal room", isOn: Binding(
            get: { player.coast != nil },
            set: { player.coast = $0 ? CoastalMix() : nil }
        ))
        .accessibilityIdentifier("soundscape.coast")
        if let mix = $player.coast.whilePresent() {
            VStack(alignment: .leading, spacing: 10) {
                Text(player.mode == .study ? "Bowed glass · Reading" : "Felt keys · Coding")
                    .font(.subheadline)
                Toggle("Let the timer move the window", isOn: Binding(
                    get: { mix.opening.wrappedValue == nil },
                    set: { mix.opening.wrappedValue = $0 ? nil : player.coastalOpening }
                ))
                if let opening = mix.opening.whilePresent() {
                    SoundscapeParamSlider(title: "Window opening", value: opening, tint: player.mode.accentColor)
                }
                DisclosureGroup("Weather") {
                    SoundscapeParamSlider(title: "Surf", value: mix.surf, tint: player.mode.accentColor)
                    SoundscapeParamSlider(title: "Wind", value: mix.wind, tint: player.mode.accentColor)
                    SoundscapeParamSlider(title: "Rain on glass", value: mix.rain, tint: player.mode.accentColor)
                }
                Text("Open the window to bring the sea closer. Choose the eye button for Zen.")
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        layout {
            Button(player.mode == .focus ? "Compare for coding" : "Compare for reading") { comparing = true }
                .disabled(!player.canCompare)
            if player.personalProfile.canUndoComparison(for: player.mode) {
                Button("Undo choice", action: player.undoComparison)
            }
        }
        .sheet(isPresented: $comparing) { ComparePassages(player: player) }
        if player.isPlaying { Text("Pause to compare two versions.").font(.caption).foregroundStyle(.secondary) }
    }
}

private struct ComparePassages: View {
    let player: SoundscapePlayer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let trial = player.comparison
        VStack(alignment: .leading, spacing: 18) {
            Text(player.mode == .study ? "Reading" : "Coding").font(.title2.bold())
            Text("Listen to both clips to the end. Your choice sets the tone for this mode on this device.")
            if trial.ready {
                ForEach(0..<2, id: \.self) { i in
                    let letter = i == 0 ? "A" : "B"
                    HStack {
                        Button {
                            if trial.current == i { trial.stop() } else { player.audition(i) }
                        } label: {
                            Label(trial.current == i ? "Stop \(letter)" : "Play \(letter)",
                                  systemImage: trial.current == i ? "stop.fill" : "play.fill")
                        }
                        if trial.played.contains(i) { Image(systemName: "checkmark").accessibilityLabel("Heard") }
                        Spacer()
                        Button("Choose \(letter)") {
                            player.chooseComparison(i)
                            if trial.pair == nil { dismiss() }
                        }
                        .disabled(trial.played.count != 2)
                    }
                }
            } else {
                ProgressView("Preparing clips…")
            }
            if let error = trial.error ?? player.lastError { Text(error).font(.caption) }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .buttonStyle(.glass)
        .padding(24)
        .frame(idealWidth: 400)
        .task { await player.prepareComparison() }
        .onChange(of: trial.pair == nil) { _, closed in if closed { dismiss() } }
        .onChange(of: phase) { _, next in if next != .active { trial.stop() } }
        .onDisappear { trial.close() }
    }
}

struct TransitControls: View {
    @Bindable var player: SoundscapePlayer
    let arrivals: [SoundscapeArrival]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Soften before arrival", isOn: Binding(
                get: { player.arrival != nil },
                set: { player.arrival = $0 ? Date.now.addingTimeInterval(3600) : nil }
            ))
            if let date = $player.arrival.whilePresent() {
                let upcoming = arrivals.filter { $0.time > Date() }
                if !upcoming.isEmpty {
                    Menu("Use a booked arrival") {
                        ForEach(upcoming) { leg in
                            Button("\(leg.title) · \(leg.time.formatted(date: .abbreviated, time: .shortened))") {
                                player.arrival = leg.time
                            }
                        }
                    }
                }
                Text("Arrival").font(.subheadline)
                DatePicker("Arrival", selection: date, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .datePickerStyle(.compact)
                Button("Delay 10 min") { player.arrival = date.wrappedValue.addingTimeInterval(600) }
                Text("Only the music changes. Your alarm and timer stay as set.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Read the audio cursor directly. A hidden scene needs no animation clock or event backlog.
struct CoastalZen: View {
    let player: SoundscapePlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let moving = !reduceMotion && phase == .active && player.isPlaying
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { _ in
            scene(at: reduceMotion ? 0 : player.musicPosition.seconds, reduced: reduceMotion)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    func scene(at time: Double, reduced: Bool) -> some View {
        let seconds = reduced ? 0 : time
        let opening = reduced ? player.coast?.opening : player.coastalOpening
        let weather = CoastalWeather(seconds: seconds, opening: opening ?? 0.5)
        let mix = player.coast ?? CoastalMix()
        return Canvas { context, size in
            let w = size.width, h = size.height
            let horizon = h * 0.54
            let isDark = colorScheme == .dark
            let sky = Gradient(colors: isDark
                ? [Color(red: 0.025, green: 0.06, blue: 0.14),
                   Color(red: 0.13, green: 0.31, blue: 0.41),
                   Color(red: 0.66, green: 0.49, blue: 0.46)]
                : [Color(red: 0.66, green: 0.84, blue: 0.96),
                   Color(red: 0.84, green: 0.93, blue: 0.98),
                   Color(red: 0.98, green: 0.93, blue: 0.86)])
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(sky,
                         startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon)))
            let moon = CGPoint(x: w * 0.68, y: h * 0.32)
            let radius = min(w, h) * 0.055
            let glow = radius * 6
            context.fill(Path(ellipseIn: CGRect(x: moon.x - glow, y: moon.y - glow,
                                                 width: 2 * glow, height: 2 * glow)),
                         with: .radialGradient(Gradient(colors: [(isDark ? Color.orange.opacity(0.35) : Color.yellow.opacity(0.28)), .clear]),
                                               center: moon, startRadius: 0, endRadius: glow))
            context.fill(Path(ellipseIn: CGRect(x: moon.x - radius, y: moon.y - radius,
                                                 width: 2 * radius, height: 2 * radius)),
                         with: .color(isDark ? .white.opacity(0.82) : Color(red: 1.0, green: 0.98, blue: 0.90).opacity(0.95)))
            let ripple = weather.gust * mix.wind
            for i in 0..<18 {
                let depth = Double(i) / 18
                let y = horizon + h * 0.45 * depth * depth
                var sea = Path()
                sea.move(to: CGPoint(x: 0, y: h))
                for j in 0...80 {
                    let x = Double(j) / 80
                    let wave = sin(13 * x + seconds * 0.41 + depth * 17)
                    let crest = cos(x * 37 - seconds * 0.85 + depth * 23)
                    let lift = wave * weather.wave * mix.surf + crest * 0.38 * ripple
                    sea.addLine(to: CGPoint(x: w * x, y: y + h * (0.008 + 0.043 * depth) * lift))
                }
                sea.addLine(to: CGPoint(x: w, y: h))
                let seaColor = isDark
                    ? Color(red: 0.035, green: 0.21 - 0.14 * depth, blue: 0.29 - 0.15 * depth)
                    : Color(red: 0.56 - 0.24 * depth, green: 0.80 - 0.20 * depth, blue: 0.88 - 0.16 * depth)
                context.fill(sea, with: .color(seaColor))
                context.stroke(sea, with: .color((isDark ? Color.cyan : Color.white).opacity(0.06 + 0.16 * ripple)), lineWidth: 1)
            }
            for i in 1...32 {
                let k = Double(i)
                let x = (k * 0.618).truncatingRemainder(dividingBy: 1) * w
                let y = (k * 0.37 + seconds * (0.012 + k * 0.0007)).truncatingRemainder(dividingBy: 1) * h
                let tail = CGPoint(x: x + 1.5 * weather.glass, y: y + 3 + 15 * weather.glass)
                var streak = Path()
                streak.move(to: CGPoint(x: x, y: y))
                streak.addLine(to: tail)
                context.stroke(streak, with: .color((isDark ? Color.white : Color.teal).opacity(0.55 * weather.glass * mix.rain)), lineWidth: 1.2)
            }
        }
    }
}
