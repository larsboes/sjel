import SjelKit
import SwiftUI

struct SonyHeadphonesView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var controller: SonyHeadphonesController

    init(controller: SonyHeadphonesController = SonyHeadphonesController()) {
        self.controller = controller
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                deviceHeroCard
                HeadphoneSoundCard(sound: controller.sound)
                noiseControlCards
                if controller.isRFCOMMConnected && controller.ancMode == .ambient {
                    ambientTuningCard
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .padding(SjelSpacing.xl)
            .frame(maxWidth: 680)
        }
        .frame(maxWidth: .infinity)
        .task(id: controller.sound.audio.headphones?.id) { await controller.sound.followLink() }
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82), value: controller.ancMode)
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82), value: controller.isRFCOMMConnected)
    }

    private var deviceHeroCard: some View {
        SjelCard {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(controller.isRFCOMMConnected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12))
                        .frame(width: 54, height: 54)
                    Image(systemName: "headphones")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(controller.isRFCOMMConnected ? Color.accentColor : Color.secondary)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Sony WH / WF Control")
                        .font(.title3.weight(.semibold))
                    Label(
                        controller.statusText,
                        systemImage: controller.isRFCOMMConnected ? "checkmark.circle.fill" : "circle.dashed"
                    )
                    .font(.callout)
                    .foregroundStyle(controller.isRFCOMMConnected ? .green : .secondary)
                }
                Spacer()
                if controller.isRFCOMMConnected {
                    Button("Disconnect") {
                        controller.disconnect()
                    }
                    .buttonStyle(.glass)
                } else {
                    Button(controller.isConnecting ? "Connecting…" : "Connect") {
                        controller.connect()
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(controller.isConnecting)
                }
            }

            Divider().opacity(0.5)

            HStack {
                Picker("Bluetooth Device", selection: $controller.selectedDeviceAddress) {
                    ForEach(controller.devices) { device in
                        Text(device.isConnected ? "\(device.name) (Connected)" : device.name)
                            .tag(Optional(device.address))
                    }
                }
                .disabled(controller.isConnecting || controller.isRFCOMMConnected)
                Button {
                    controller.refreshDevices()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("Refresh paired Bluetooth devices")
                .help("Refresh paired Bluetooth devices")
            }

            Toggle("Auto-sync ANC with Soundscape mode", isOn: $controller.autoSyncWithSoundscape)
                .font(.callout)
        }
    }

    private var noiseControlCards: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Noise Control")
                    .font(.headline)
                if !controller.isRFCOMMConnected {
                    Text("Connect headphones to apply changes")
                        .font(.callout)
                        .foregroundStyle(SjelText.secondary)
                }
            }

            HStack(spacing: 12) {
                ancCard(
                    mode: .noiseCancelling,
                    title: "Noise Cancelling",
                    subtitle: "Full isolation",
                    icon: "ear.badge.waveform"
                )
                ancCard(
                    mode: .ambient,
                    title: "Ambient Sound",
                    subtitle: "Blend surroundings",
                    icon: "waveform.and.mic"
                )
                ancCard(
                    mode: .off,
                    title: "Off",
                    subtitle: "Passive seal",
                    icon: "speaker.slash"
                )
            }
            .disabled(!controller.isRFCOMMConnected)
            .opacity(controller.isRFCOMMConnected ? 1.0 : 0.55)

            HStack(spacing: 8) {
                sonyPresetButton("Deep Focus · ANC", mode: .noiseCancelling, level: 0, voice: false)
                sonyPresetButton("Walk · Ambient 14", mode: .ambient, level: 14, voice: false)
                sonyPresetButton("Office · Voice", mode: .ambient, level: 10, voice: true)
            }
            .disabled(!controller.isRFCOMMConnected)
            .opacity(controller.isRFCOMMConnected ? 1.0 : 0.55)
        }
    }

    private func sonyPresetButton(_ title: String, mode: SonyANCMode = .ambient, level: Int, voice: Bool) -> some View {
        Button(title) {
            controller.setMode(mode, level: level, voice: voice)
        }
        .font(.callout)
        .buttonStyle(.glass)
        .controlSize(.small)
    }

    private func ancCard(mode: SonyANCMode, title: String, subtitle: String, icon: String) -> some View {
        let selected = controller.confirmed?.mode == mode
        return Button {
            controller.ancMode = mode
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(SjelText.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(SjelSpacing.l)
            .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
            .sjelCardSurface()
            .contentShape(RoundedRectangle(cornerRadius: SjelRadius.card, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var ambientTuningCard: some View {
        SjelCard {
            HStack {
                Text("Ambient Transparency")
                    .font(.headline)
                Spacer()
                Text("\(Int(controller.ambientLevel)) / 20")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(SjelText.secondary)
            }

            Slider(value: $controller.ambientLevel, in: 1...20, step: 1)

            HStack(spacing: 8) {
                sonyPresetButton("Quiet Office", level: 6, voice: true)
                sonyPresetButton("Street Walk", level: 14, voice: false)
                sonyPresetButton("Full Awareness", level: 20, voice: true)
                Spacer()
                Toggle("Focus on Voice", isOn: $controller.focusOnVoice)
            }
        }
    }
}
