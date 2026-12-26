import SjelKit
import SwiftUI

/// The one prominent button on Today. It follows the composer's order, so the most urgent moment
/// that offers an action gets it. Finance comes last, because its import is routine work.
enum TodayPrimaryAction: Equatable {
    case moment(Moment.Kind)
    case financeImport

    static func choose(moments: [Moment], eventHasPlace: Bool, canImport: Bool) -> Self? {
        let first = moments.first { moment in
            guard moment.prominence != .quiet else { return false }
            return switch moment.kind {
            case .departure, .trip, .homelab, .windDown, .focus: true
            // Without a place there is no "When to leave", only a link to the calendar.
            case .event: eventHasPlace
            case .decisions: if case .decision = moment.action?.route { true } else { false }
            // The composer adds an action only when the advice can be used now.
            case .recovery, .earlyStart, .week: moment.action != nil
            case .tasks, .playing, .access, .decisionsUnknown: false
            }
        }
        if let first { return .moment(first.kind) }
        return canImport ? .financeImport : nil
    }
}

/// Glass for a control on a card. Only the primary action is prominent.
struct ActionButtonStyle: PrimitiveButtonStyle {
    let isPrimary: Bool

    func makeBody(configuration: Configuration) -> some View {
        if isPrimary {
            Button(configuration).buttonStyle(.glassProminent)
        } else {
            Button(configuration).buttonStyle(.glass)
        }
    }
}

/// A filled button for a control on glass, because glass does not go on glass.
struct FilledButtonStyle: PrimitiveButtonStyle {
    let isPrimary: Bool

    func makeBody(configuration: Configuration) -> some View {
        if isPrimary {
            Button(configuration).buttonStyle(.borderedProminent)
        } else {
            Button(configuration).buttonStyle(.bordered)
        }
    }
}

/// A text link in the accent colour. The system's `.link` style is always blue.
struct SjelLinkButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Link(configuration: configuration) }

    private struct Link: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration

        var body: some View {
            Button(configuration)
                .buttonStyle(.borderless)
                .foregroundStyle(isEnabled ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                .pointerStyle(.link)
        }
    }
}

extension PrimitiveButtonStyle where Self == SjelLinkButtonStyle {
    static var sjelLink: SjelLinkButtonStyle { SjelLinkButtonStyle() }
}
