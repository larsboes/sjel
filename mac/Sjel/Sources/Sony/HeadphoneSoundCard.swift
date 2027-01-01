import SjelKit
import SwiftUI

/// How the connected Bluetooth headphones sound now, and which microphone the Mac uses.
struct HeadphoneSoundCard: View {
    @Bindable var sound: HeadphoneSound

    var body: some View {
        SjelCard {
            VStack(alignment: .leading, spacing: SjelSpacing.m) {
                if let headphones = sound.audio.headphones {
                    HStack {
                        Label {
                            Text(sound.audio.isCallMode ? "Call mode" : "Full quality")
                        } icon: {
                            Image(systemName: sound.audio.isCallMode ? "phone.fill" : "music.note")
                                .foregroundStyle(sound.audio.isCallMode ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                        }
                        .font(.headline)
                        Spacer()
                        Text(headphones.name).foregroundStyle(SjelText.secondary)
                    }
                    if sound.audio.isCallMode {
                        Text(callReason).font(.callout).fixedSize(horizontal: false, vertical: true)
                    } else {
                        figures
                    }
                } else {
                    Label("The sound does not play on Bluetooth headphones.", systemImage: "headphones")
                        .foregroundStyle(SjelText.secondary)
                }
                Divider().opacity(0.5)
                microphone
            }
        }
    }

    private var callReason: String {
        let apps = Set(sound.audio.callApps).sorted()
        guard !apps.isEmpty else { return "The headset microphone is on, so the sound is muffled." }
        return "\(apps.formatted(.list(type: .and))) \(apps.count == 1 ? "uses" : "use") the headset microphone, so the sound is muffled."
    }

    private var linkDetail: String? {
        if let lost = sound.link.lost, lost > 0 { return "\(lost) packets lost" }
        return sound.link.resent.map { "\(Int($0.rounded())) % sent again" }
    }

    private var figures: some View {
        HStack(alignment: .top, spacing: SjelSpacing.l) {
            figure("Codec", sound.link.codec ?? "Unknown", sound.link.kbps.map { "up to \($0) kbps" })
            figure("Link", sound.link.quality?.rawValue ?? (sound.linkUnavailable || sound.link.resent != nil ? "Unknown" : "No sound"),
                   linkDetail, warns: sound.link.quality == .losing)
                .help("Lost Bluetooth packets in the last minute. Packets that the Mac sent again still arrive and do not change the sound.")
            figure("Signal", sound.link.signal.map { "\($0) dBm" } ?? "–", nil)
                .help("Closer to 0 is stronger. Many packets sent again at a strong signal point to interference or a second connected device.")
        }
    }

    private func figure(_ title: String, _ value: String, _ detail: String?, warns: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(SjelText.secondary)
            HStack(spacing: SjelSpacing.xs) {
                if warns { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true) }
                Text(value).font(.title3.weight(.semibold).monospacedDigit())
            }
            if let detail { Text(detail).font(.caption.monospacedDigit()).foregroundStyle(SjelText.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var microphone: some View {
        HStack {
            Label(sound.audio.input?.name ?? "No microphone", systemImage: "mic")
                .accessibilityLabel("Microphone: \(sound.audio.input?.name ?? "none")")
            Spacer()
            if let other = sound.otherMicrophone {
                Button("Use \(other.name)") { sound.useOtherMicrophone() }.buttonStyle(.bordered)
            }
        }
        .font(.callout)
        Toggle("Keep this Mac’s microphone when Bluetooth headphones connect", isOn: $sound.keepsMicrophone)
            .font(.callout)
        if sound.isContested {
            Label {
                Text("Another app keeps choosing the headset microphone. Change the input order in that app.")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
