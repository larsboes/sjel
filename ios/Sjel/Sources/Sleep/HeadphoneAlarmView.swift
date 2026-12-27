import SjelKit
import CoreLocation
import MapKit
import SoundscapeKit
import SwiftUI
import UIKit

/// Fires once when the phone enters a circle around a chosen destination: a station, an airport, any place.
@MainActor
@Observable
final class ArrivalMonitor {
    var searchQuery = ""
    var searchResults: [MKMapItem] = []
    var destination: MKMapItem?
    var radiusMeters: Double = 3000
    var isMonitoring = false
    var statusMessage: String?

    private var serviceSession: CLServiceSession?
    private var monitor: CLMonitor?
    private var eventTask: Task<Void, Never>?
    private var onArrival: (() -> Void)?
    private let defaults: UserDefaults
    private static let monitorName = "SjelArrivalMonitor"
    private static let conditionID = "io.github.larsboes.sjel.arrival"
    private static let armedKey = "sjel.arrivalMonitor.armed"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var hasCreatedMonitor: Bool { monitor != nil || monitorCreation != nil }

    func restoreIfNeeded(onArrival: @escaping () -> Void) async {
        self.onArrival = onArrival
        // Without a key an older version may have left a watch on. Look once.
        guard defaults.object(forKey: Self.armedKey) as? Bool ?? true else { return }
        let monitor = await ensureMonitor()
        if await monitor.record(for: Self.conditionID) != nil {
            isMonitoring = true
            if statusMessage == nil {
                statusMessage = "An arrival watch from an earlier session is still on."
            }
            startEventLoop(monitor: monitor)
        } else {
            defaults.set(false, forKey: Self.armedKey)
        }
    }

    func searchDestinations() async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.resultTypes = [.pointOfInterest, .address]
        let search = MKLocalSearch(request: request)
        if let response = try? await search.start() {
            searchResults = Array(response.mapItems.prefix(6))
        }
    }

    func startMonitoring(destination: MKMapItem, onArrival: @escaping () -> Void) {
        self.destination = destination
        self.onArrival = onArrival
        serviceSession?.invalidate()
        serviceSession = CLServiceSession(authorization: .always)

        let center = destination.location.coordinate
        let clampedRadius = min(max(radiusMeters, 500), 10_000)
        let name = destination.name ?? "destination"
        isMonitoring = true
        defaults.set(true, forKey: Self.armedKey)
        statusMessage = "Watching \(name) (\(Int(clampedRadius / 1000)) km radius)."

        Task {
            let monitor = await ensureMonitor()
            await monitor.remove(Self.conditionID)
            let condition = CLMonitor.CircularGeographicCondition(center: center, radius: clampedRadius)
            await monitor.add(condition, identifier: Self.conditionID, assuming: .unsatisfied)
            startEventLoop(monitor: monitor)
        }
    }

    func stopMonitoring() {
        let wasArmed = defaults.bool(forKey: Self.armedKey)
        defaults.set(false, forKey: Self.armedKey)
        eventTask?.cancel()
        eventTask = nil
        serviceSession?.invalidate()
        serviceSession = nil
        isMonitoring = false
        statusMessage = nil
        guard monitor != nil || monitorCreation != nil || wasArmed else { return }
        Task {
            let monitor = await ensureMonitor()
            await monitor.remove(Self.conditionID)
        }
    }

    /// CoreLocation allows one open monitor per name, so overlapping callers share one creation.
    private var monitorCreation: Task<CLMonitor, Never>?

    private func ensureMonitor() async -> CLMonitor {
        if let monitor { return monitor }
        if let monitorCreation { return await monitorCreation.value }
        let creation = Task { await CLMonitor(Self.monitorName) }
        monitorCreation = creation
        let created = await creation.value
        self.monitor = created
        return created
    }

    private func startEventLoop(monitor: CLMonitor) {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            do {
                for try await event in await monitor.events {
                    guard !Task.isCancelled, let self else { return }
                    guard event.identifier == Self.conditionID else { continue }
                    if event.authorizationDenied || event.authorizationDeniedGlobally {
                        self.statusMessage = "Location permission is required for arrival watches."
                        continue
                    }
                    if event.state == .satisfied {
                        await monitor.remove(Self.conditionID)
                        self.defaults.set(false, forKey: Self.armedKey)
                        self.isMonitoring = false
                        self.serviceSession?.invalidate()
                        self.serviceSession = nil
                        self.statusMessage = "Arriving at \(self.destination?.name ?? "your destination")."
                        self.onArrival?()
                        return
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.statusMessage = error.localizedDescription
            }
        }
    }
}

/// One headphones-only alarm for any rest: a focus block, a nap, a train or a flight.
/// Speaker audio stays blocked; without headphones only haptics fire.
struct HeadphoneAlarmView: View {
    private enum AlarmMode: String, CaseIterable, Identifiable {
        case timer = "Timer"
        case arrival = "Arrival Watch"
        case nap = "Nap"
        var id: String { rawValue }
    }

    @Environment(Vault.self) var vault
    @Environment(TripModel.self) private var trips
    @Bindable var soundscape: SoundscapePlayer
    var sleep: SleepCycleController?
    @Bindable var monitor: ArrivalMonitor
    var trackedLeg: BookedLeg? = nil
    @State private var alarmMode: AlarmMode = .timer
    private var upcomingLegs: [BookedLeg] {
        if let trackedLeg { return [trackedLeg] }
        return trips.booked.filter { Self.wakeMinutes(for: $0) != nil }
    }
    @State private var napKind: SleepSessionKind = .timedNap
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private var availableModes: [AlarmMode] {
        sleep == nil ? [.timer, .arrival] : AlarmMode.allCases
    }

    var body: some View {
        SjelForm(hour: TodayClock.hour) {
            Section("Output") {
                HStack {
                    Image(systemName: soundscape.routeStatus.isHeadphones ? "headphones" : "speaker.slash")
                        .foregroundStyle(soundscape.routeStatus.isHeadphones ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(soundscape.routeStatus.outputName)
                            .font(.headline)
                        Text(
                            soundscape.routeStatus.isHeadphones
                                ? "Headphones connected. The chime uses media volume."
                                : "No headphones. The speaker will stay silent."
                        )
                        .font(.subheadline)
                        .foregroundStyle(SjelText.secondary)
                        .accessibilityIdentifier("soundscape.alarm.route")
                    }
                }
                if let blocked = soundscape.wakeGuardBlockedReason {
                    Text(blocked)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let target = soundscape.headphoneAlarmTargetDate {
                    Label("Wake at \(target.formatted(date: .omitted, time: .shortened))", systemImage: "alarm.fill")
                        .font(.headline.monospacedDigit())
                    Button("Cancel timer", role: .destructive) { soundscape.cancelHeadphoneAlarm() }
                } else {
                    Text("No timer set")
                        .foregroundStyle(SjelText.secondary)
                        .accessibilityIdentifier("soundscape.alarm.noTimer")
                }
                if monitor.isMonitoring {
                    Label("Arrival watch active", systemImage: "location.fill")
                    Button("Stop arrival watch", role: .destructive) { monitor.stopMonitoring() }
                }
            }

            Section {
                Picker("Alarm mode", selection: $alarmMode) {
                    ForEach(availableModes) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if alarmMode == .timer {
                Section {
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 6))
                    layout {
                        ForEach([15, 25, 45, 60, 90], id: \.self) { mins in
                            Button {
                                soundscape.scheduleHeadphoneAlarm(minutes: mins)
                            } label: {
                                Text(typeSize.isAccessibilitySize ? "\(mins) min" : "\(mins)")
                                    .monospacedDigit()
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Wake in \(mins) minutes")
                        }
                    }
                } header: {
                    Text(soundscape.headphoneAlarmTargetDate == nil ? "Wake in (minutes)" : "Replace timer (minutes)")
                } footer: {
                    Text("Choose a duration to start the timer. The sound keeps playing until the chime.")
                }

                if !upcomingLegs.isEmpty {
                    Section {
                        ForEach(upcomingLegs.prefix(4)) { leg in
                            Button {
                                armForLeg(leg)
                            } label: {
                                HStack {
                                    Label("\(leg.code) → \(leg.destination)", systemImage: leg.mode.systemImage)
                                        .font(.caption.weight(.medium))
                                    Spacer()
                                    Text(leg.arrives.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(SjelText.secondary)
                                }
                            }
                            .disabled(Self.wakeMinutes(for: leg) == nil)
                            .accessibilityIdentifier("alarm.leg.\(leg.id)")
                        }
                    } header: {
                        Text(trackedLeg == nil ? "Upcoming trips" : "Tracked trip")
                    } footer: {
                        Text("Tap to wake \(Self.trainLeadMinutes) min before a train arrives or \(Self.flightLeadMinutes) min before a flight lands. For a train, also search the destination for an arrival watch.")
                    }
                }
            }

            if alarmMode == .arrival {
                Section {
                    HStack {
                        TextField("Search station, airport or place…", text: $monitor.searchQuery)
                            .textInputAutocapitalization(.words)
                            .submitLabel(.search)
                            .onSubmit {
                                Task { await monitor.searchDestinations() }
                            }
                        Button("Find") {
                            Task { await monitor.searchDestinations() }
                        }
                    }

                    Picker("Alert radius", selection: $monitor.radiusMeters) {
                        Text("1 km").tag(1000.0)
                        Text("3 km").tag(3000.0)
                        Text("10 km").tag(10000.0)
                    }
                    .pickerStyle(.menu)

                    if let status = monitor.statusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(SjelText.secondary)
                    }

                    ForEach(monitor.searchResults, id: \.self) { item in
                        Button {
                            let soundscape = soundscape
                            let sleep = sleep
                            monitor.startMonitoring(destination: item) {
                                Self.triggerArrivalWake(soundscape: soundscape, sleep: sleep)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name ?? "Place")
                                    .font(.body)
                                if let subtitle = item.address?.shortAddress {
                                    Text(subtitle)
                                        .font(.caption)
                                        .foregroundStyle(SjelText.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Arrival Watch")
                } footer: {
                    Text("Ground travel only. In flight the phone gets no reliable location, so use the timer or an upcoming flight.")
                }
            }

            if alarmMode == .nap, let sleep {
                @Bindable var bindableSleep = sleep
                Section("Headphones-only nap") {
                    Picker("Nap", selection: $napKind) {
                        ForEach(SleepSessionKind.allCases.filter(\.isNap)) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .pickerStyle(.menu)
                    if napKind != .cycleNap {
                        Picker("Duration", selection: $bindableSleep.napMinutes) {
                            ForEach(napKind.minuteChoices(including: sleep.napMinutes), id: \.self) { mins in
                                Text("\(mins) min").tag(mins)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    Button {
                        sleep.startNap(
                            kind: napKind,
                            minutes: napKind == .cycleNap ? nil : sleep.napMinutes,
                            headphoneOnly: true,
                            player: soundscape
                        )
                        dismiss()
                    } label: {
                        Label("Start \(napKind.title), headphones only", systemImage: "headphones")
                    }
                    .disabled(sleep.phase != .idle && sleep.phase != .morning)
                }
            }
        }
        .navigationTitle("Headphone Alarm")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Test wake now", systemImage: "bell.and.waves.left.and.right") {
                        triggerArrivalWake()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("Alarm options")
            }
        }
        .task {
            if trackedLeg == nil { await trips.load(vault: vault) }
        }
        .onChange(of: napKind) { _, kind in
            guard let sleep else { return }
            if kind == .powerNap, !(10...40).contains(sleep.napMinutes) { sleep.napMinutes = 25 }
            if kind == .timedNap, sleep.napMinutes < 30 { sleep.napMinutes = 45 }
        }
    }

    static let trainLeadMinutes = 10
    static let flightLeadMinutes = 30

    static func wakeMinutes(for leg: BookedLeg, now: Date = .now) -> Int? {
        let lead = leg.mode == .flight ? flightLeadMinutes : trainLeadMinutes
        let minutes = Int(ceil(leg.arrives.timeIntervalSince(now) / 60)) - lead
        return minutes > 0 ? minutes : nil
    }

    /// The timer uses the scheduled arrival. Location monitoring needs a separate choice.
    private func armForLeg(_ leg: BookedLeg) {
        guard let minutes = Self.wakeMinutes(for: leg) else { return }
        soundscape.scheduleHeadphoneAlarm(minutes: minutes)
        if leg.mode == .train {
            monitor.searchQuery = leg.destination
            Task { await monitor.searchDestinations() }
        }
    }

    static func triggerArrivalWake(soundscape: SoundscapePlayer, sleep: SleepCycleController?) {
        if let sleep, sleep.phase == .windDown || sleep.phase == .asleep {
            sleep.wakeOnArrival(player: soundscape)
            if sleep.wakeGuardBlocked {
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.warning)
            }
            return
        }
        let playedAudio = soundscape.triggerHeadphoneOnlyWakeUp()
        if !playedAudio {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.warning)
        }
    }

    private func triggerArrivalWake() {
        Self.triggerArrivalWake(soundscape: soundscape, sleep: sleep)
    }
}
