import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct TransitTripLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TransitTripAttributes.self) { context in
            TransitLiveActivityContent(attributes: context.attributes, state: context.state, isStale: context.isStale)
                .widgetURL(URL(string: "sjel://transit"))
                .activityBackgroundTint(Color(red: 0.04, green: 0.06, blue: 0.10).opacity(0.84))
                .activitySystemActionForegroundColor(
                    (context.state.bailoutHint != nil || context.state.transferConfidencePct < 50) ? .orange : .tripAccent
                )
        } dynamicIsland: { context in
            let state = context.state
            let isBailout = state.bailoutHint != nil || state.transferConfidencePct < 50
            let accent: Color = isBailout ? .orange : .tripAccent

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.currentLeg)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text(context.attributes.destination)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(state.compactBadge)
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(accent)
                            .dimmed(context.isStale)
                        if context.isStale, let asOf = state.asOf {
                            Text(asOf).font(.caption2).foregroundStyle(.orange)
                        } else if let eta = state.expectedArrival {
                            Text("ETA \(eta.formatted(date: .omitted, time: .shortened))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        } else if let p90 = state.p90Arrival {
                            Text("By \(p90.formatted(date: .omitted, time: .shortened))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 8) {
                        Group {
                            if let bailout = state.bailoutHint {
                                Label(bailout, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .lineLimit(2)
                            } else if let transfer = state.nextTransfer {
                                Text("Transfer: \(transfer)")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.75))
                                    .lineLimit(1)
                            } else {
                                Text(context.attributes.legsSummary)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        Button(intent: EndTransitTripActivityIntent()) {
                            Label("Arrived", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.16), in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } compactLeading: {
                Image(systemName: isBailout ? "exclamationmark.triangle.fill" : context.attributes.systemImage)
                    .foregroundStyle(accent)
            } compactTrailing: {
                Text(state.compactBadge)
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(accent)
                    .dimmed(context.isStale)
            } minimal: {
                Image(systemName: context.attributes.systemImage)
                    .foregroundStyle(accent)
            }
            .widgetURL(URL(string: "sjel://transit"))
        }
        .supplementalActivityFamilies([.small])
    }
}

private struct TransitLiveActivityContent: View {
    @Environment(\.activityFamily) private var activityFamily
    let attributes: TransitTripAttributes
    let state: TransitTripAttributes.ContentState
    /// The live values are old, because Sjel was closed or the source did not answer.
    let isStale: Bool

    var body: some View {
        let isBailout = state.bailoutHint != nil || state.transferConfidencePct < 50
        let accent: Color = isBailout ? .orange : .tripAccent

        if activityFamily == .small {
            // Compact Apple Watch Smart Stack layout
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: isBailout ? "exclamationmark.triangle.fill" : attributes.systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                    Text(state.currentLeg)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(state.compactBadge)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(accent)
                        .dimmed(isStale)
                }
                HStack(spacing: 4) {
                    Text(isStale ? state.asOf ?? attributes.destination : attributes.destination)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if let eta = state.expectedArrival {
                        if eta > Date() {
                            Text(eta, style: .timer)
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        } else {
                            Text("Arrived")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        } else {
            ZStack {
                RadialGradient(
                    colors: [accent.opacity(0.20), .clear],
                    center: .topLeading,
                    startRadius: 8,
                    endRadius: 220
                )

                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label(attributes.legsSummary, systemImage: attributes.systemImage)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if let platform = state.platform, !platform.isEmpty {
                            Text("\(attributes.platformLabel) \(platform)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background((state.platformChanged ? Color.orange : Color.white).opacity(0.22), in: Capsule())
                                .overlay(
                                    Capsule().strokeBorder(
                                        (state.platformChanged ? Color.orange : Color.white).opacity(0.35),
                                        lineWidth: 0.75
                                    )
                                )
                                .foregroundStyle(state.platformChanged ? .orange : .white)
                                .dimmed(isStale)
                        }
                        Spacer(minLength: 4)
                        Text(state.badge)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(accent.opacity(0.26), in: Capsule())
                            .foregroundStyle(accent)
                            .dimmed(isStale)
                    }

                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(attributes.origin) → \(attributes.destination)")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white.opacity(0.88))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            if isStale, let asOf = state.asOf {
                                Text(asOf)
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.orange)
                            } else if let eta = state.expectedArrival, eta > Date() {
                                Text("Arrives \(eta.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.62))
                            }
                        }
                        Spacer(minLength: 4)
                        if let eta = state.expectedArrival {
                            if eta > Date() {
                                Text(eta, style: .timer)
                                    .font(.title2.weight(.bold).monospacedDigit())
                                    .contentTransition(.numericText())
                                    .foregroundStyle(.white)
                                    .multilineTextAlignment(.trailing)
                                    .frame(maxWidth: 88)
                            } else {
                                Text("Arrived \(eta.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(.green)
                            }
                        } else if let p90 = state.p90Arrival {
                            Text("By \(p90.formatted(date: .omitted, time: .shortened))")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                        }
                    }

                    if let eta = state.expectedArrival, eta > Date() {
                        let windowStart = min(Date(), eta.addingTimeInterval(-3600))
                        ProgressView(timerInterval: windowStart...eta, countsDown: false) {
                            EmptyView()
                        } currentValueLabel: {
                            EmptyView()
                        }
                        .tint(accent)
                    }

                    if let note = state.note, !note.isEmpty {
                        Text(note)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(state.delayMin > 0 ? .orange : .white.opacity(0.75))
                            .lineLimit(1)
                    }

                    HStack(alignment: .center, spacing: 8) {
                        Group {
                            if let bailout = state.bailoutHint {
                                HStack(spacing: 5) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.caption2)
                                    Text(bailout)
                                        .font(.caption2.weight(.semibold))
                                        .lineLimit(2)
                                }
                                .foregroundStyle(.orange)
                            } else if let transfer = state.nextTransfer {
                                Label(transfer, systemImage: "arrow.triangle.swap")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.76))
                                    .lineLimit(1)
                            } else {
                                Label(state.currentLeg, systemImage: attributes.systemImage)
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        Button(intent: EndTransitTripActivityIntent()) {
                            Label("Arrived", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.white.opacity(0.16), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
        }
    }
}

private extension View {
    func dimmed(_ isOld: Bool) -> some View { opacity(isOld ? 0.45 : 1) }
}

private extension Color {
    /// The app's accent in dark appearance. The Live Activity is dark in every appearance.
    static let tripAccent = Color(red: 0x6F / 255, green: 0xD6 / 255, blue: 0xD8 / 255)
}

extension TransitTripAttributes.ContentState {
    /// "As of 10:23", for live values that are old.
    var asOf: String? { answeredAt.map { "As of \($0.formatted(date: .omitted, time: .shortened))" } }

    /// A booked leg shows its delay. A searched route shows the transfer confidence.
    var badge: String {
        guard expectedArrival != nil else { return "\(transferConfidencePct)% safe" }
        return delayMin > 0 ? "+\(delayMin) min" : "On time"
    }

    var compactBadge: String {
        guard expectedArrival != nil else { return "\(transferConfidencePct)%" }
        return delayMin > 0 ? "+\(delayMin)" : "✓"
    }
}
