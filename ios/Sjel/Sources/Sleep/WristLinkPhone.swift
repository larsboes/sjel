import Foundation
import SoundscapeKit
import WatchConnectivity

/// The iPhone end of the night link to the Watch app. Sends the plan as application context
/// (the Watch reads the latest one when it wakes for the smart alarm) and the wake both ways.
/// API: WatchConnectivity `updateApplicationContext`, `sendMessage`, `transferUserInfo`.
final class WristLinkPhone: NSObject, WCSessionDelegate, @unchecked Sendable {
    @MainActor private weak var night: SleepCycleController?
    @MainActor private var latestNight: WristNight?
    @MainActor private var hasContextUpdate = false
    @MainActor private var latestSoundscapePlaying: Bool?
    @MainActor private var latestSoundscapeMode: String?
    @MainActor private var latestSoundscapeModeTitle: String?
    @MainActor var onHeart: (([(date: Date, bpm: Double)]) -> Void)?
    @MainActor var onSoundscapeCommand: ((String) -> Void)?
    @MainActor var onStopFromWrist: (() -> Void)?

    @MainActor
    func attach(_ night: SleepCycleController) {
        guard WCSession.isSupported() else { return }
        self.night = night
        night.onNightChange = { [weak self] wrist in self?.send(wrist) }
        night.onWake = { [weak self] reason in self?.sendWake(reason) }
        night.onStopNight = { [weak self] in self?.sendStop() }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    @MainActor
    func sendSoundscapeState(isPlaying: Bool, modeRawValue: String, modeTitle: String) {
        let changed = latestSoundscapePlaying != isPlaying
            || latestSoundscapeMode != modeRawValue
            || latestSoundscapeModeTitle != modeTitle
        guard changed else { return }
        latestSoundscapePlaying = isPlaying
        latestSoundscapeMode = modeRawValue
        latestSoundscapeModeTitle = modeTitle
        hasContextUpdate = true
        publishContext()
        let session = WCSession.default
        if session.activationState == .activated, session.isWatchAppInstalled, session.isReachable {
            session.sendMessage([
                WristLink.soundscapePlayingKey: isPlaying,
                WristLink.soundscapeModeKey: modeRawValue,
                WristLink.soundscapeModeTitleKey: modeTitle,
            ], replyHandler: nil, errorHandler: nil)
        }
    }

    @MainActor
    private func send(_ wrist: WristNight?) {
        latestNight = wrist
        hasContextUpdate = true
        night?.watchAlarmArmed = false
        publishContext()
    }

    @MainActor
    private func publishContext() {
        let session = WCSession.default
        guard hasContextUpdate, session.activationState == .activated,
              session.isPaired, session.isWatchAppInstalled else { return }
        // A changing value makes WatchConnectivity deliver a re-sent, otherwise identical plan,
        // so the Watch re-arms and reports its status again.
        var context: [String: Any] = ["sent": Date().timeIntervalSince1970]
        if let data = latestNight?.encoded() { context[WristLink.nightKey] = data }
        if let playing = latestSoundscapePlaying { context[WristLink.soundscapePlayingKey] = playing }
        if let mode = latestSoundscapeMode { context[WristLink.soundscapeModeKey] = mode }
        if let title = latestSoundscapeModeTitle { context[WristLink.soundscapeModeTitleKey] = title }
        try? session.updateApplicationContext(context)
    }

    @MainActor
    private func readArmStatus() {
        let session = WCSession.default
        night?.watchConnected = session.isPaired && session.isWatchAppInstalled
        let status = WristArmStatus.decode(session.receivedApplicationContext[WristLink.armStatusKey] as? Data)
        night?.watchAlarmArmed = session.isPaired && session.isWatchAppInstalled && status?.confirms(latestNight) == true
    }

    private func sendWake(_ reason: WakeReason) {
        let session = WCSession.default
        guard session.activationState == .activated, session.isWatchAppInstalled else { return }
        let message = [WristLink.wakeKey: reason.rawValue]
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil) { _ in session.transferUserInfo(message) }
        } else {
            session.transferUserInfo(message)
        }
    }

    private func sendStop() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isWatchAppInstalled else { return }
        let message: [String: Any] = [WristLink.stopKey: true]
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil) { _ in session.transferUserInfo(message) }
        } else {
            session.transferUserInfo(message)
        }
    }

    private func receive(_ payload: [String: Any]) {
        let heart = WristLink.unpackHeart(payload[WristLink.heartKey])
        if !heart.isEmpty { Task { @MainActor in self.onHeart?(heart) } }
        if let command = payload[WristLink.commandKey] as? String {
            Task { @MainActor in self.onSoundscapeCommand?(command) }
        }
        if payload[WristLink.stopKey] as? Bool == true {
            Task { @MainActor in self.onStopFromWrist?() }
        }
        guard let raw = payload[WristLink.wakeKey] as? String, let reason = WakeReason(rawValue: raw) else { return }
        Task { @MainActor in self.night?.wakeFromWrist(reason) }
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        guard state == .activated else { return }
        Task { @MainActor in self.readArmStatus(); self.publishContext() }
    }
    func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in self.readArmStatus(); self.publishContext() }
    }
    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.readArmStatus() }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { WCSession.default.activate() }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { receive(message) }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) { receive(userInfo) }
}
