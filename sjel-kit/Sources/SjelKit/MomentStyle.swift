/// How the iPhone and its widgets name and draw a kind of moment. `MomentComposer` picks and orders the moments.
extension Moment.Kind {
    /// The line above the lead title.
    public var caption: String {
        switch self {
        case .departure: "Next departure"
        case .trip: "On the way"
        case .event: "Next event"
        case .windDown: "Tonight"
        case .focus: "Focus"
        case .playing: "Playing"
        case .tasks: "Tasks"
        case .decisions, .decisionsUnknown: "Decisions"
        case .access: "Access"
        case .homelab: "Homelab"
        case .recovery: "Recovery"
        case .earlyStart: "Tomorrow"
        case .week: "Your week"
        }
    }

    /// The lead button when the moment brings no action of its own.
    public var openTitle: String {
        switch self {
        case .departure, .trip: "Open Travel"
        case .homelab: "Open Homelab"
        case .recovery, .earlyStart, .week, .windDown: "Open Sleep"
        default: "Open"
        }
    }

    public var symbol: String {
        switch self {
        case .departure, .trip: "tram.fill"
        case .event: "calendar"
        case .windDown: "moon.stars.fill"
        case .focus: "timer"
        case .playing: "waveform"
        case .tasks: "checklist"
        case .decisions, .decisionsUnknown: "bell.badge"
        case .access: "lock"
        case .homelab: "server.rack"
        case .recovery: "bed.double"
        case .earlyStart: "alarm"
        case .week: "chart.bar"
        }
    }
}
