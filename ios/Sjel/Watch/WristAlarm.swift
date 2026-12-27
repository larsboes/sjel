import CoreMotion
import Foundation
import HealthKit
import Observation
import os
import SleepCore
import WatchConnectivity
import WatchKit
import WidgetKit

/// The wrist half of the sleep alarm. The iPhone sends tonight's plan; this schedules a watchOS
/// smart-alarm session over the last 30 minutes before the latest wake time. During the session
/// it reads wrist motion and heart rate, applies the same `WakeRule` as the iPhone, and taps the
/// wrist at the chosen cycle end.
/// API: WatchKit `WKExtendedRuntimeSession` (`start(at:)`, `notifyUser(hapticType:repeatHandler:)`),
/// background mode `alarm`; rules from Apple, "Using extended runtime sessions".
///
/// Why wrist signals and not the Watch's own sleep stages: HealthKit writes the stages some time
/// after the night, with no promise of minutes, so no app can read them live (Apple DTS,
/// developer.apple.com/forums/thread/804512). Inside a smart-alarm window, a developer reported no
/// sleep analysis at all; the advice there is heart rate and accelerometer (forums/thread/772957).
/// Why not an all-night workout session: an Apple engineer calls it "most likely not appropriate"
/// for sleep, it drains the battery (forums/thread/770968), and nobody confirms whether it leaves
/// the Watch's own sleep tracking intact. That tracking feeds `SleepProfile`, so it must stay.
@MainActor
@Observable
final class WristAlarm: NSObject {
    static let shared = WristAlarm()

    enum State: Equatable {
        case noNight, scheduling, armed(Date), listening, ringing(WakeReason), done, failed(String)
    }

    private(set) var state: State = .noNight
    private(set) var night: WristNight?
    private(set) var latestHeartRate: Double?
    private(set) var activeMinutes = 0
    private(set) var phoneSoundscapePlaying: Bool?
    private(set) var phoneSoundscapeMode: String?
    private(set) var phoneSoundscapeModeTitle: String?

    /// A wrist moves more than a mattress; jolts above this count. My estimate, not measured.
    static let wristJolt = 0.05

    private var session: WKExtendedRuntimeSession?
    private var scheduledWakeAnchor: Date?
    private let link = WatchLink()
    private let motion = CMMotionManager()
    private let health = HKHealthStore()
    private var heartQuery: HKAnchoredObjectQuery?
    private var heart: [(date: Date, bpm: Double)] = []
    private var movement: MovementLog?
    private let joltAccumulator = JoltAccumulator(threshold: WristAlarm.wristJolt)
    private let motionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "io.github.larsboes.sjel.watch.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()
    private var loop: Task<Void, Never>?
    private var fallbackHapticTask: Task<Void, Never>?
    private var lastPublishedWidgetState: WatchWidgetSnapshotState?
    /// Readings that the iPhone does not have yet.
    private var unsentHeart: [(date: Date, bpm: Double)] = []
    private var lastHeartSend: Date = .distantPast
    private static let heartSendInterval: TimeInterval = 15

    private struct WatchWidgetSnapshotState: Equatable {
        let modeTitle: String
        let isPlaying: Bool
        let wakeTarget: Date?
        let windowEnd: Date?
    }

    private final class JoltAccumulator: Sendable {
        private struct State {
            var jolts: UInt16 = 0
            var last: CMAcceleration?
        }
        private let threshold: Double
        private let state = OSAllocatedUnfairLock(initialState: State())

        init(threshold: Double) { self.threshold = threshold }

        func reset() {
            state.withLock { $0 = State() }
        }

        func record(_ a: CMAcceleration) {
            state.withLock { s in
                if let p = s.last {
                    let dx = a.x - p.x, dy = a.y - p.y, dz = a.z - p.z
                    if (dx * dx + dy * dy + dz * dz) > threshold * threshold {
                        s.jolts &+= 1
                    }
                }
                s.last = a
            }
        }

        func drain() -> UInt16 {
            state.withLock { s in
                let count = s.jolts
                s.jolts = 0
                return count
            }
        }
    }

    func start() {
        link.onContextUpdate = { [weak self] night, soundscape in
            self?.receivedContext(night: night, soundscape: soundscape)
        }
        link.onSoundscapeState = { [weak self] playing, mode, title in
            self?.phoneSoundscapePlaying = playing
            self?.phoneSoundscapeMode = mode
            self?.phoneSoundscapeModeTitle = title
            self?.publishWatchWidgetSnapshot()
        }
        link.onWake = { [weak self] reason in self?.ring(reason, tellPhone: false) }
        link.onStop = { [weak self] in self?.stop(tellPhone: false) }
        link.activate()
    }

    @discardableResult
    func sendSoundscapeCommand(_ command: String) -> Bool {
        link.sendSoundscapeCommand(command)
    }

    // MARK: - Plan from the iPhone

    private func receivedContext(night: WristNight?, soundscape: (playing: Bool, mode: String?, title: String?)?) {
        self.night = night
        if let soundscape {
            self.phoneSoundscapePlaying = soundscape.playing
            self.phoneSoundscapeMode = soundscape.mode
            self.phoneSoundscapeModeTitle = soundscape.title
        }
        publishWatchWidgetSnapshot()
        if WKApplication.shared().applicationState == .active { arm() }
        else { reportArmStatus() }
    }

    private func publishWatchWidgetSnapshot() {
        let state = WatchWidgetSnapshotState(
            modeTitle: phoneSoundscapeModeTitle ?? phoneSoundscapeMode?.capitalized ?? "Soundscape",
            isPlaying: phoneSoundscapePlaying ?? false,
            wakeTarget: night?.plan.target,
            windowEnd: night?.plan.windowEnd
        )
        guard state != lastPublishedWidgetState else { return }
        lastPublishedWidgetState = state
        let defaults = UserDefaults(suiteName: "group.io.github.larsboes.sjel") ?? .standard
        defaults.set(state.modeTitle, forKey: "watch.soundscapeModeTitle")
        defaults.set(state.isPlaying, forKey: "watch.soundscapePlaying")
        if let wakeTarget = state.wakeTarget, let windowEnd = state.windowEnd {
            defaults.set(wakeTarget, forKey: "watch.wakeTarget")
            defaults.set(windowEnd, forKey: "watch.windowEnd")
        } else {
            defaults.removeObject(forKey: "watch.wakeTarget")
            defaults.removeObject(forKey: "watch.windowEnd")
        }
        WidgetCenter.shared.reloadTimelines(ofKind: "io.github.larsboes.sjel.watch.widget")
    }

    /// Schedules, moves or cancels the session to match the plan. The app must be active for
    /// any of these (WatchKit error `mustBeActiveToStartOrSchedule`).
    func arm() {
        switch state {
        case .listening, .ringing: reportArmStatus(); return
        default: break
        }
        guard let night else {
            disarm()
            state = .noNight
            return
        }
        let now = Date()
        let anchor = night.wakeAnchor
        if scheduledWakeAnchor == anchor,
           session?.state == .scheduled || (session?.state == .notStarted && state == .scheduling) {
            reportArmStatus()
            return
        }
        guard anchor > now.addingTimeInterval(120) else { reportArmStatus(); return }
        session?.invalidate()
        requestHeartRate()
        let start = night.sessionStart(now: now)
        let session = WKExtendedRuntimeSession()
        session.delegate = self
        self.session = session
        scheduledWakeAnchor = anchor
        state = .scheduling
        session.start(at: start)
        confirmSchedule(ObjectIdentifier(session), start: start)
    }

    private func confirmSchedule(_ id: ObjectIdentifier, start: Date) {
        Task { [weak self] in
            // There is no did-schedule delegate callback. Don't assume start(at:) succeeded.
            for _ in 0..<10 {
                guard let self, let session = self.session, ObjectIdentifier(session) == id,
                      self.state == .scheduling else { return }
                if session.state == .scheduled {
                    self.state = .armed(start)
                    self.reportArmStatus()
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard let self, self.session.map({ ObjectIdentifier($0) }) == id,
                  self.state == .scheduling else { return }
            self.state = .failed("watchOS did not confirm scheduling.")
            self.reportArmStatus()
        }
    }

    private func reportArmStatus() {
        guard let night, let id = night.planID else { return }
        let matches = scheduledWakeAnchor == night.wakeAnchor
        let scheduled = matches && session?.state == .scheduled
        let running = matches && session?.state == .running
            && session?.expirationDate.map { $0 >= night.wakeAnchor } == true
        link.sendArmStatus(WristArmStatus(planID: id, armed: scheduled || running))
    }

    /// A session scheduled with `start(at:)` can only be invalidated while the app is active
    /// (Apple, "Using extended runtime sessions"). From the background, this may do nothing.
    func disarm() {
        if let session, session.state == .scheduled || session.state == .running { session.invalidate() }
        session = nil
        scheduledWakeAnchor = nil
        stopSensors()
        if night == nil { state = .noNight }
        reportArmStatus()
    }

    /// The system relaunched the app for the scheduled session.
    func adopt(_ session: WKExtendedRuntimeSession) {
        session.delegate = self
        self.session = session
        night = link.latestNight()
    }

    // MARK: - Session

    /// Called on a relaunch too: the app may have been killed since `arm()`, so the plan comes
    /// from the last received application context, not from memory.
    private func began() {
        night = link.latestNight() ?? night
        guard night != nil else {
            // The night ended on the iPhone after this was scheduled.
            session?.invalidate()
            state = .noNight
            return
        }
        state = .listening
        reportArmStatus()
        startSensors()
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { break }
                self.tick(now: Date())
            }
        }
    }

    private func tick(now: Date) {
        guard let night, state == .listening, var log = movement else { return }
        let minute = Int(now.timeIntervalSince(log.start) / 60)
        if minute > log.epochs.count {
            log.append(joltAccumulator.drain())
            while log.epochs.count < minute { log.append(0) }
            movement = log
            activeMinutes = log.epochs.filter { $0 >= MovementLog.activeEpoch }.count
        }
        if now.timeIntervalSince(lastHeartSend) >= Self.heartSendInterval { sendHeart(now: now) }
        // The movement threshold of the plan is for the mattress. The wrist keeps its own.
        let restless = log.restless || HeartTrend.rising(heart, now: now, rise: night.effectiveThresholds.heartRateRiseBpm)
        if let reason = WakeRule.decide(now: now, plan: night.plan, restless: restless, allowEarly: night.allowEarly) {
            ring(reason == .movementAtCycleEnd ? .wristAtCycleEnd : reason, tellPhone: true)
        }
    }

    private func sendHeart(now: Date) {
        guard !unsentHeart.isEmpty, link.sendHeart(unsentHeart) else { return }
        unsentHeart = []
        lastHeartSend = now
    }

    private nonisolated static func hapticStep(for tap: Int) -> (WKHapticType, TimeInterval) {
        switch tap {
        case 1..<4: return (.directionUp, 5.0)
        case 4..<10: return (.notification, 3.0)
        case 10..<19: return (.retry, 2.0)
        default: return (.failure, 1.2)
        }
    }

    /// Taps the wrist until I stop it, escalating in intensity and cadence if I don't get up.
    /// `notifyUser` only works on a session from `start(at:)` that is running; if the session isn't
    /// running (e.g. Watch app is foregrounded or woken by message), a repeating device haptic loop
    /// still fires so the wrist vibrates either way.
    func ring(_ reason: WakeReason, tellPhone: Bool) {
        if case .ringing = state { return }
        state = .ringing(reason)
        stopSensors()
        if let session, session.state == .running {
            var taps = 0
            session.notifyUser(hapticType: .directionUp) { type in
                taps += 1
                let (haptic, interval) = Self.hapticStep(for: taps)
                type.pointee = haptic
                return interval
            }
        } else {
            startFallbackHaptics()
        }
        // First the readings: the iPhone stores the rise at the moment of the wake.
        sendHeart(now: Date())
        if tellPhone { link.sendWake(reason) }
    }

    private func startFallbackHaptics() {
        fallbackHapticTask?.cancel()
        fallbackHapticTask = Task { [weak self] in
            var taps = 0
            while !Task.isCancelled {
                guard let self, case .ringing = self.state else { break }
                taps += 1
                let (haptic, interval) = Self.hapticStep(for: taps)
                WKInterfaceDevice.current().play(haptic)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    /// "I'm up" on the Watch.
    func stop(tellPhone: Bool = true) {
        fallbackHapticTask?.cancel()
        fallbackHapticTask = nil
        session?.invalidate()
        ended()
        if tellPhone { link.sendStop() }
    }

    private func ended() {
        fallbackHapticTask?.cancel()
        fallbackHapticTask = nil
        stopSensors()
        session = nil
        scheduledWakeAnchor = nil
        state = .done
        reportArmStatus()
    }

    // MARK: - Sensors

    private func startSensors() {
        movement = MovementLog(start: Date())
        joltAccumulator.reset()
        activeMinutes = 0
        if motion.isAccelerometerAvailable {
            let accumulator = joltAccumulator
            motion.accelerometerUpdateInterval = 0.1
            motion.startAccelerometerUpdates(to: motionQueue) { data, _ in
                guard let a = data?.acceleration else { return }
                accumulator.record(a)
            }
        }
        startHeartRate()
    }

    private func stopSensors() {
        loop?.cancel()
        loop = nil
        if motion.isAccelerometerActive { motion.stopAccelerometerUpdates() }
        if let heartQuery { health.stop(heartQuery) }
        heartQuery = nil
    }

    private func requestHeartRate() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        let type = HKQuantityType(.heartRate)
        health.requestAuthorization(toShare: [], read: [type]) { _, _ in }
    }

    /// The sample rate during a smart-alarm session is not documented. Apple only says the session
    /// is for monitoring "heart rate and motion". `HeartTrend` needs 3 samples before it can say
    /// anything, so a sparse rate makes it fall back to motion alone. Not measured yet.
    private func startHeartRate() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        heart = []
        unsentHeart = []
        let predicate = HKQuery.predicateForSamples(withStart: Date().addingTimeInterval(-20 * 60), end: nil)
        let handler: @Sendable ([HKSample]?) -> Void = { [weak self] samples in
            let unit = HKUnit.count().unitDivided(by: .minute())
            let values = (samples as? [HKQuantitySample] ?? []).map { ($0.endDate, $0.quantity.doubleValue(for: unit)) }
            guard !values.isEmpty else { return }
            Task { @MainActor in
                guard let self else { return }
                let incoming = values.map { (date: $0.0, bpm: $0.1) }.sorted { $0.date < $1.date }
                let needsSort = self.heart.last.map { last in incoming.first.map { $0.date < last.date } ?? false } ?? false
                self.heart.append(contentsOf: incoming)
                self.unsentHeart.append(contentsOf: incoming)
                if needsSort {
                    self.heart.sort { $0.date < $1.date }
                }
                // Keep a rolling 45-minute window so heart-rate memory stays bounded.
                let cutoff = Date().addingTimeInterval(-45 * 60)
                if let firstValid = self.heart.firstIndex(where: { $0.date >= cutoff }), firstValid > 0 {
                    self.heart.removeFirst(firstValid)
                }
                self.latestHeartRate = self.heart.last?.bpm
            }
        }
        let query = HKAnchoredObjectQuery(type: HKQuantityType(.heartRate), predicate: predicate, anchor: nil,
                                          limit: HKObjectQueryNoLimit) { _, samples, _, _, _ in handler(samples) }
        query.updateHandler = { _, samples, _, _, _ in handler(samples) }
        health.execute(query)
        heartQuery = query
    }
}

extension WristAlarm: WKExtendedRuntimeSessionDelegate {
    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        let id = ObjectIdentifier(extendedRuntimeSession)
        Task { @MainActor in
            guard self.session.map({ ObjectIdentifier($0) }) == id else { return }
            self.began()
        }
    }

    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {
        // Last chance before the session ends: a session that never taps makes watchOS warn.
        let id = ObjectIdentifier(extendedRuntimeSession)
        Task { @MainActor in
            guard self.session.map({ ObjectIdentifier($0) }) == id, self.state == .listening else { return }
            self.ring(.deadline, tellPhone: true)
        }
    }

    nonisolated func extendedRuntimeSession(_ extendedRuntimeSession: WKExtendedRuntimeSession,
                                            didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason,
                                            error: Error?) {
        let id = ObjectIdentifier(extendedRuntimeSession)
        let message = error?.localizedDescription
        Task { @MainActor in
            // Invalidating the previous schedule must not clear a newer session.
            guard self.session.map({ ObjectIdentifier($0) }) == id else { return }
            self.ended()
            if reason == .error, let message { self.state = .failed(message) }
        }
    }
}

/// The Watch end of the night link.
final class WatchLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    @MainActor var onContextUpdate: ((WristNight?, (playing: Bool, mode: String?, title: String?)?) -> Void)?
    @MainActor var onSoundscapeState: ((Bool, String?, String?) -> Void)?
    @MainActor var onWake: ((WakeReason) -> Void)?
    @MainActor var onStop: (() -> Void)?

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func latestNight() -> WristNight? {
        WristNight.decode(WCSession.default.receivedApplicationContext[WristLink.nightKey] as? Data)
    }

    func sendArmStatus(_ status: WristArmStatus) {
        let session = WCSession.default
        guard session.activationState == .activated, let data = status.encoded() else { return }
        try? session.updateApplicationContext([WristLink.armStatusKey: data])
    }

    /// False when the iPhone is out of reach. The caller then keeps the readings for the next try.
    func sendHeart(_ samples: [(date: Date, bpm: Double)]) -> Bool {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return false }
        session.sendMessage([WristLink.heartKey: WristLink.packHeart(samples)], replyHandler: nil, errorHandler: nil)
        return true
    }

    func sendSoundscapeCommand(_ command: String) -> Bool {
        let session = WCSession.default
        guard session.activationState == .activated else { return false }
        let message = [WristLink.commandKey: command]
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil) { _ in session.transferUserInfo(message) }
        } else {
            session.transferUserInfo(message)
        }
        return true
    }

    func sendWake(_ reason: WakeReason) {
        let session = WCSession.default
        let message = [WristLink.wakeKey: reason.rawValue]
        // Whether `isReachable` is true while both apps run in the background is not verified.
        // `transferUserInfo` is queued and delivered later, so it is the fallback, not the main path.
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil) { _ in session.transferUserInfo(message) }
        } else {
            session.transferUserInfo(message)
        }
    }

    func sendStop() {
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let message: [String: Any] = [WristLink.stopKey: true]
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil) { _ in session.transferUserInfo(message) }
        } else {
            session.transferUserInfo(message)
        }
    }

    private func deliver(context: [String: Any]) {
        let night = WristNight.decode(context[WristLink.nightKey] as? Data)
        let soundscape: (playing: Bool, mode: String?, title: String?)? = (context[WristLink.soundscapePlayingKey] as? Bool).map {
            ($0, context[WristLink.soundscapeModeKey] as? String, context[WristLink.soundscapeModeTitleKey] as? String)
        }
        Task { @MainActor in
            self.onContextUpdate?(night, soundscape)
        }
    }

    private func deliver(wake payload: [String: Any]) {
        if let playing = payload[WristLink.soundscapePlayingKey] as? Bool {
            let mode = payload[WristLink.soundscapeModeKey] as? String
            let title = payload[WristLink.soundscapeModeTitleKey] as? String
            Task { @MainActor in self.onSoundscapeState?(playing, mode, title) }
        }
        if payload[WristLink.stopKey] as? Bool == true {
            Task { @MainActor in self.onStop?() }
            return
        }
        guard let raw = payload[WristLink.wakeKey] as? String, let reason = WakeReason(rawValue: raw) else { return }
        Task { @MainActor in self.onWake?(reason) }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        deliver(context: session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        deliver(context: applicationContext)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { deliver(wake: message) }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) { deliver(wake: userInfo) }
}
