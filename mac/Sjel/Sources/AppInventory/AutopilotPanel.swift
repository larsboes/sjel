import SjelKit
import SwiftUI

/// The one autopilot panel, at the top of Projects: the last run, the daily schedule and the events.
/// Needs You shows only the events that need a decision, and links here for the rest.
extension AppInventoryView {
    /// What the autopilot did: its commits first, then the other events that are not seen yet.
    var autopilotEvents: [AutopilotStatus.Event] {
        let events = autopilot?.events ?? []
        return events.filter { !$0.commit.isEmpty } + events.filter { $0.commit.isEmpty && !$0.seen }
    }

    var autopilotPanel: some View {
        let events = autopilotEvents, marked = markedItem
        let running = autopilotRunning || autopilotProgress != nil
        return SjelCard(spacing: SjelSpacing.s, padding: SjelSpacing.m) {
            lineWithButtons {
                StatusLabel(autopilotLine, systemImage: autopilotIsHealthy ? "airplane.circle" : "exclamationmark.triangle",
                            tint: autopilotIsHealthy ? .accentColor : .orange)
                    .font(.callout)
            } buttons: {
                Button(running ? "Running…" : "Run Now") { runAutopilot(["run"]) }
                    .buttonStyle(.glass)
                    .disabled(running)
                    .help("Scan, update own projects (clean checkout, project check, local commit), watch clients and forks. Takes a few minutes.")
                moreMenu {
                    Button(driftScheduleInstalled ? "Turn Off Daily Run…" : "Turn On Daily Run…") {
                        pendingRemediation = .driftSchedule(enable: !driftScheduleInstalled)
                    }
                    Button("Mark All Seen") { runAutopilot(AutopilotStatus.allSeenArguments) }
                        .disabled((autopilot?.unseen ?? 0) == 0)
                }
                .help("The daily run starts once a day after 09:00. A preview comes first.")
            }
            if !events.isEmpty {
                DisclosureGroup("Events (\(events.count))", isExpanded: $autopilotExpanded) {
                    LazyVStack(alignment: .leading, spacing: SjelSpacing.xs) {
                        ForEach(events.prefix(showAllEvents ? events.count : 5)) { autopilotEventLine($0, marked: marked) }
                        if events.count > 5 {
                            Button(showAllEvents ? "Show fewer" : "Show all \(events.count) events") { showAllEvents.toggle() }
                                .buttonStyle(.sjelLink)
                        }
                    }
                    .padding(.top, SjelSpacing.xs)
                    .padding(.horizontal, SjelSpacing.s)
                }
                .font(.callout)
            }
        }
        .accessibilityIdentifier("sjel.apps.autopilotPanel")
    }

    private func autopilotEventLine(_ event: AutopilotStatus.Event, marked: InspectedItem?) -> some View {
        let tint: Color = event.severity == "urgent" ? .red : (event.severity == "action" ? .orange : .secondary)
        return inspectorRow(event.title, detail: event.undone ? "Undone" : event.detail, systemImage: Self.autopilotIcon(event), tint: tint,
                            isSelected: marked == .event(event.id)) { inspect(.event(event.id)) } trailing: {
            Text(event.time.prefix(10)).font(.footnote.monospacedDigit()).foregroundStyle(SjelText.secondary)
        }
    }

    /// One event with its evidence: the changed files, the project check, the rescan and the actions.
    @ViewBuilder
    func eventInspector(_ id: String) -> some View {
        if let event = autopilot?.events.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: SjelSpacing.l) {
                VStack(alignment: .leading, spacing: SjelSpacing.xs) {
                    Text(event.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Text([event.project, event.time.replacing("T", with: " "), event.undone ? "undone" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .foregroundStyle(SjelText.secondary)
                }
                if !event.detail.isEmpty { inspectorSection("What happened") { Text(event.detail) } }
                if !event.files.isEmpty { inspectorSection("Changed") { ForEach(event.files, id: \.self) { Text($0).font(.footnote.monospaced()) } } }
                if !event.check.isEmpty {
                    inspectorSection("Check") {
                        Text(event.knownFailures == 0 ? "Passed: \(event.check)" : "No new failures: \(event.check) · \(event.knownFailures) known")
                    }
                }
                if !event.verification.isEmpty { inspectorSection("Rescan") { Text(event.verification.joined(separator: "\n")) } }
                inspectorActions {
                    if !event.commit.isEmpty, event.commit.allSatisfy(\.isHexDigit), !event.repo.isEmpty {
                        Button("Show Diff · \(event.commit)") {
                            openInRex(["git", "-C", event.repo, "show", "--no-ext-diff", event.commit, "--"])
                        }
                    }
                    if !event.commit.isEmpty && !event.undone {
                        Button("Undo") { runAutopilot(["undo", "--repo", event.repo, "--commit", event.commit]) }
                            .help("git revert \(event.commit) and snooze these updates so the autopilot does not reapply them")
                    }
                    if !event.seen, let arguments = event.seenArguments {
                        Button("Mark Seen") { runAutopilot(arguments) }
                            .help("Mark this event as seen. The others stay.")
                    }
                }
            }
        } else {
            ContentUnavailableView("Event gone", systemImage: "checkmark.seal", description: Text("The autopilot no longer lists it."))
        }
    }

    static func autopilotIcon(_ e: AutopilotStatus.Event) -> String {
        switch e.kind {
        case "auto": e.key.hasPrefix("auto-commit:") ? "checkmark.circle" : "pause.circle"
        case "watch": "eye"
        case "upstream": "arrow.triangle.branch"
        case "tools": "wrench.and.screwdriver"
        case "eol": "hourglass"
        case "actions": "gearshape.2"
        default: "circle"
        }
    }
}
