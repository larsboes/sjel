import SoundscapeKit
import SjelKit
import SwiftUI

extension Binding {
    /// SwiftUI can read a disappearing editor after its optional value has been cleared.
    /// Keep a readable snapshot without letting a late edit restore a dismissed option.
    func whilePresent<Wrapped: Sendable>() -> Binding<Wrapped>? where Value == Wrapped? {
        guard let current = wrappedValue else { return nil }
        return Binding<Wrapped>(
            get: { wrappedValue ?? current },
            set: { if wrappedValue != nil { wrappedValue = $0 } }
        )
    }
}

enum SoundscapePanel: String, Hashable {
    case timer, sound, tune, scene, plan

    var title: String {
        switch self {
        case .timer: "Timer"
        case .sound: "Sound"
        case .tune: "Tune"
        case .scene: "Scene"
        case .plan: "Sleep plan"
        }
    }

    static let width: CGFloat = 356

    static func docks(in available: CGFloat) -> Bool {
        #if os(macOS)
        available >= width + 380
        #else
        false
        #endif
    }
}

/// The same editor fits beside the player or inside a sheet. Only its contents scroll.
struct SoundscapeSettings<Transfer: View>: View {
    @Bindable var player: SoundscapePlayer
    @Bindable var night: SleepCycleController
    let isSleep: Bool
    @Binding var selection: SoundscapePanel
    @Binding var nap: NapOptions
    let arrivals: [SoundscapeArrival]
    let trailingInset: CGFloat
    let close: () -> Void
    @ViewBuilder let transfer: () -> Transfer
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color { player.mode.accentColor.readable(in: colorScheme) }

    private var tabs: [SoundscapePanel] {
        // Tune changes the sound that plays, which on the Sleep page can be another one.
        if isSleep { return player.mode.anchor == .sleep ? [.plan, .tune] : [.plan] }
        // Tune shapes the sound of a mode. An own sound has its parts instead.
        if player.isOwnSound { return [.timer, .sound, .scene] }
        return switch player.mode {
        case .adaptive: [.timer, .tune, .scene]
        default: [.timer, .sound, .tune, .scene]
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack {
                    Text(isSleep ? "Sleep" : player.soundTitle)
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Button("Done", action: close)
                        .buttonStyle(.plain)
                        .font(.body.weight(.medium))
                        .foregroundStyle(accent)
                        .keyboardShortcut(.cancelAction)
                        .frame(minHeight: 40)
                        .accessibilityIdentifier("soundscape.settings.close")
                }
                .padding(.trailing, trailingInset)
                if typeSize.isAccessibilitySize {
                    tabPicker.pickerStyle(.menu)
                } else {
                    tabPicker.pickerStyle(.segmented)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch selection {
                    case .timer:
                        SessionTimerSettings(player: player)
                    case .sound:
                        if player.isOwnSound { OwnSoundMixer(player: player) }
                        SoundSettings(player: player, arrivals: arrivals)
                    case .tune:
                        SoundscapeTunePanel(player: player)
                        transfer()
                    case .scene:
                        ScenePicker(player: player)
                    case .plan:
                        SleepSettings(player: player, night: night, nap: $nap)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
            .id(selection)
        }
        .background {
            LinearGradient(colors: [player.mode.accentColor.opacity(0.14), .clear],
                           startPoint: .top, endPoint: .center)
                .background(.regularMaterial)
                .ignoresSafeArea()
        }
        #if os(macOS)
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .toggleStyle(SettingsSwitch())
        #else
        .toggleStyle(.switch)
        #endif
        .tint(accent)
    }

    private var tabPicker: some View {
        Picker("Settings", selection: $selection) {
            ForEach(tabs, id: \.self) { tab in Text(tab.title).tag(tab) }
        }
        .labelsHidden()
        .accessibilityIdentifier("soundscape.settings.tabs")
    }
}

#if os(macOS)
private struct SettingsSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.accessibilityHidden(true)
            Spacer(minLength: 10)
            Toggle(configuration).labelsHidden().toggleStyle(.switch)
        }
    }
}
#endif

extension EnvironmentValues {
    /// The settings stand on a page of their own, as cards on its sky.
    @Entry var settingsAreCards = false
}

struct SettingsGroup<Content: View>: View {
    @Environment(\.settingsAreCards) private var areCards
    let title: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            let group = VStack(alignment: .leading, spacing: 14, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            if areCards {
                group.sjelCardSurface()
            } else {
                group.background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
            }
        }
    }
}

/// Give a segmented control the full row. A menu avoids clipped segments at large type.
struct SettingsPicker<Value: Hashable, Choices: View>: View {
    let title: String
    @Binding var value: Value
    @ViewBuilder let choices: () -> Choices
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).fixedSize(horizontal: false, vertical: true)
            let picker = Picker(title, selection: $value, content: choices).labelsHidden()
            if typeSize.isAccessibilitySize {
                picker.pickerStyle(.menu)
            } else {
                picker.pickerStyle(.segmented)
            }
        }
    }
}

private struct SessionTimerSettings: View {
    @Bindable var player: SoundscapePlayer
    @ScaledMetric private var minimum: CGFloat = 108

    var body: some View {
        if player.mode == .transit {
            SettingsGroup("Headphone alarm") {
                if let remaining = player.headphoneAlarmRemainingSeconds {
                    Text("Wake in \(Int(ceil(remaining / 60))) min")
                    Button("Cancel alarm", role: .destructive) { player.cancelHeadphoneAlarm() }
                }
                Text("The chime plays only through headphones.")
                    .font(.subheadline).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum))]) {
                    ForEach([15, 30, 45], id: \.self) { minutes in
                        Button("Wake in \(minutes) min") { player.scheduleHeadphoneAlarm(minutes: minutes) }
                    }
                }.buttonStyle(.glass)
                Button("Clear playback timer") { player.clearTimer() }
            }
        } else {
            SettingsGroup("Play for") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum))]) {
                    duration(nil)
                    ForEach(player.mode == .meditate ? [5, 10, 15, 20] : [25, 50, 90], id: \.self) { duration($0) }
                }
            }
        }

        if player.flowCycle.isEnabled || (player.mode != .meditate && player.mode != .transit) {
            SettingsGroup("Flow") {
                Toggle("Alternate focus and breaks", isOn: Binding(
                    get: { player.flowCycle.isEnabled },
                    set: { if $0 != player.flowCycle.isEnabled { player.toggleFlowCycle() } }
                ))
                if player.flowCycle.isEnabled {
                    Text(player.flowCycle.isBreak ? "On break" : "Focus block \(player.flowCycle.completedFocusBlocks + 1)")
                        .foregroundStyle(.secondary)
                    ForEach([(25, 5), (50, 10), (90, 15)], id: \.0) { work, rest in
                        Button {
                            player.startFlowCycle(focusMinutes: work, breakMinutes: rest)
                        } label: {
                            HStack {
                                Text("\(work) min focus · \(rest) min break")
                                Spacer()
                                if player.flowCycle.focusMinutes == work && player.flowCycle.breakMinutes == rest {
                                    Image(systemName: "checkmark").foregroundStyle(player.mode.accentColor)
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
        if player.lastCompletedPreset != nil {
            Button("Repeat last session", systemImage: "arrow.counterclockwise") { player.repeatLastSession() }
        }
    }

    private func duration(_ minutes: Int?) -> some View {
        let selected = player.session.durationSeconds == minutes.map { TimeInterval($0 * 60) }
        return Button {
            if let minutes { player.startTimedSession(minutes: minutes) } else { player.clearTimer() }
        } label: {
            HStack(spacing: 4) {
                if selected { Image(systemName: "checkmark") }
                Text(minutes.map { "\($0) min" } ?? "No timer")
            }
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(selected ? player.mode.accentColor.opacity(0.24) : .primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: SjelRadius.inset))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
