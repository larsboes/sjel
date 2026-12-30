import SoundscapeKit
import SwiftUI

/// One quiet line when another device plays or runs a night, from `SjelSync`. Shows nothing
/// without sync or activity elsewhere.
struct ElsewhereLine: View {
    let sync: SjelSync?

    var body: some View {
        if let sync, let first = sync.activeElsewhere().first {
            Label(Self.text(device: first.device, status: first.status), systemImage: Self.symbol(first.device))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("soundscape.elsewhere")
        }
    }

    static func text(device: String, status: SyncLiveStatus) -> String {
        if let night = status.night {
            let kind = night.kind == "overnight" ? "Night" : "Nap"
            return "\(kind) running on \(device) until \(night.endsBy.formatted(date: .omitted, time: .shortened))"
        }
        if let end = status.sessionEndDate {
            return "\(status.ownTitle ?? status.mode.title) playing on \(device) until \(end.formatted(date: .omitted, time: .shortened))"
        }
        return "\(status.ownTitle ?? status.mode.title) playing on \(device)"
    }

    private static func symbol(_ device: String) -> String {
        switch device {
        case "Mac": "laptopcomputer"
        case "Watch": "applewatch"
        default: "iphone"
        }
    }
}
