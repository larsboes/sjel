import Foundation
import os
import simd
#if os(iOS)
import AudioToolbox
import CoreHaptics
#endif
#if os(iOS) && canImport(CoreMotion)
import CoreMotion
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

/// What plays through the night.
public enum NightSound: String, CaseIterable, Codable, Sendable, Identifiable {
    case deepDrift, warmRain, nightTrain, duskRoom, crystalBowls, resonantBowls, woodenTrain, rainOnGlass

    public var id: String { rawValue }
    // Deep Drift uses the Sleep engine. The other persisted IDs match their bedside rooms.
    var room: BedsideRoom? { BedsideRoom(rawValue: rawValue) }
    public var title: String { room?.title ?? "Deep Drift" }

    public var systemImage: String {
        switch self {
        case .deepDrift: "moon.stars"
        case .warmRain: "cloud.rain"
        case .rainOnGlass: "cloud.drizzle"
        case .nightTrain: "tram"
        case .woodenTrain: "tram.fill"
        case .duskRoom: "lamp.floor"
        case .crystalBowls: "circle.circle"
        case .resonantBowls: "circle.hexagongrid"
        }
    }

    @MainActor
    public func apply(to player: SoundscapePlayer) {
        if let room {
            player.bedsideRoom = room
            player.mode = .bedside
        } else {
            player.mode = .sleep
        }
    }
}

/// Absolute times for the iPhone system alarms. Critical wake keeps its second alarm at the deadline.
public struct SleepBackupSchedule: Equatable, Sendable {
    public let first: Date
    public let followUp: Date?

    init(first: Date, followUp: Date?) {
        self.first = first
        self.followUp = followUp
    }

    static func forNight(_ plan: WakePlan, now: Date) -> Self? {
        if let fixedStart = plan.fixedStart {
            guard plan.windowEnd > now else { return nil }
            let first = min(plan.windowEnd, max(fixedStart, now.addingTimeInterval(5)))
            return .init(first: first, followUp: first < plan.windowEnd ? plan.windowEnd : nil)
        }
        return after(plan.windowEnd.addingTimeInterval(60))
    }

    static func after(_ first: Date) -> Self {
        .init(first: first, followUp: first.addingTimeInterval(120))
    }
}

/// The iPhone uses AlarmKit. Replacing a schedule must leave the previous alarms in place on failure.
@MainActor
public protocol SleepBackupAlarm: AnyObject {
    func schedule(_ schedule: SleepBackupSchedule) async throws
    func cancel() async
}

/// One logged night.
public struct NightRecord: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public let bedtime: Date
    public let onset: Date?
    public let windowStart: Date
    public let windowEnd: Date
    public let cycleMinutes: Double
    public let plannedWake: Date
    public let wake: Date?
    public let reason: WakeReason?
    public let stoppedAt: Date
    public let sound: NightSound
    public let movement: MovementLog
    /// The event that moved the latest wake time earlier, if any.
    public var event: MorningEvent?
    /// Tapped on the morning screen.
    public var feeling: WakeFeeling?
    /// From the Watch night in Apple Health, filled in at the next sync.
    public var watchOnset: Date?
    public var stageAtWake: SleepStage?
    /// Overnight, power nap, full-cycle nap, or timed nap. Nil in older logs means overnight.
    public var kind: SleepSessionKind?
    /// Observed Watch heart-rate rise (bpm above session median) at wake time, when available.
    public var wakeHeartRateRiseBpm: Double?

    public var sessionKind: SleepSessionKind { kind ?? .overnight }

    var needsHeartRise: Bool { sessionKind == .overnight && wake != nil && wakeHeartRateRiseBpm == nil }

    /// Cycles slept from onset to wake. Close to a whole number means the wake hit a cycle end.
    public var cycles: Double? {
        guard let onset, let wake else { return nil }
        return wake.timeIntervalSince(onset) / (cycleMinutes * 60)
    }

    public var sleptHours: Double {
        (wake ?? stoppedAt).timeIntervalSince(onset ?? bedtime) / 3600
    }
}

public struct NightLogStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            self.fileURL = SoundscapeStorage.file("nights.json")
        }
    }

    /// Empty only when there is no file. See `SoundscapeStorage.read`.
    public func load() throws -> [NightRecord] {
        try SoundscapeStorage.read([NightRecord].self, from: fileURL) ?? []
    }

    /// Moves an unreadable log to a free name beside it, so a new night can be saved and the old bytes stay for a repair.
    func moveAside() throws {
        let name = "\(fileURL.deletingPathExtension().lastPathComponent)-unreadable-\(UUID().uuidString).json"
        try FileManager.default.moveItem(at: fileURL, to: fileURL.deletingLastPathComponent().appending(path: name))
    }

    public func save(_ records: [NightRecord]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(records).write(to: fileURL, options: .atomic)
    }
}

/// A saved alarm schedule preset (e.g. Weekday, Early Train, Weekend).
public struct SleepAlarmPreset: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var hour: Int
    public var minute: Int
    public var windowMinutes: Int
    public var headphoneOnlyWake: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        hour: Int,
        minute: Int,
        windowMinutes: Int = 30,
        headphoneOnlyWake: Bool = false
    ) {
        self.id = id
        self.name = name
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
        self.windowMinutes = windowMinutes
        self.headphoneOnlyWake = headphoneOnlyWake
    }

    public var timeString: String {
        String(format: "%02d:%02d", hour, minute)
    }

    public static let defaults: [SleepAlarmPreset] = [
        SleepAlarmPreset(name: "Weekday", hour: 7, minute: 0, windowMinutes: 30, headphoneOnlyWake: false),
        SleepAlarmPreset(name: "Early", hour: 6, minute: 0, windowMinutes: 20, headphoneOnlyWake: false),
        SleepAlarmPreset(name: "Weekend", hour: 8, minute: 30, windowMinutes: 45, headphoneOnlyWake: false)
    ]
}

/// One night from bed to alarm, together with the soundscape player.
@MainActor
@Observable
public final class SleepCycleController {
    public enum Phase: Equatable, Sendable {
        case idle, windDown, asleep, waking, morning
    }

    // Settings, kept across launches.
    public var wakeHour: Int { didSet { save() } }
    public var wakeMinute: Int { didSet { save() } }
    /// The planned bedtime in minutes after midnight. Nil until I set one: then five full cycles fit before the alarm.
    public private(set) var bedMinutes: Int? { didSet { save() } }
    /// Tells me every evening when to wind down. This device only, so that not all of them ring.
    public private(set) var remindsBedtime: Bool { didSet { save() } }
    public private(set) var reminderProblem: String?
    public var windowMinutes: Int { didSet { save() } }
    public var sound: NightSound { didSet { save() } }
    public var nightLevel: Double {
        didSet {
            save()
            applyNightLevelNow()
        }
    }
    /// True once I move the night volume during this night. The wind-down fade then stops, so the
    /// slider is heard at once instead of minutes later.
    private var nightLevelSetByHand = false
    public var windDownMinutes: Int { didSet { save() } }
    /// Take the first calendar event of the morning into account.
    public var useCalendar: Bool { didSet { save() } }
    /// Minutes from waking to leaving for the first event, travel included.
    public var readyMinutes: Int { didSet { save() } }
    /// Strictly block speaker audio during wake-up (chime plays only over headphones; Watch/haptics still fire).
    public var headphoneOnlyWake: Bool { didSet { save() } }
    /// Default power nap or timed nap duration in minutes.
    public var napMinutes: Int { didSet { save() } }
    /// Selected tab in the Sleep plan panel (overnight, powerNap, cycleNap, timedNap).
    public var selectedPlanKind: SleepSessionKind = .overnight
    /// Per-night opt-in. Does not change saved presets or nap behavior.
    public var criticalWakeTonight = false
    public static let criticalWakeWindowMinutes = 45
    /// Saved alarm presets for 1-tap switching between weekday, early, and weekend schedules.
    public var alarmPresets: [SleepAlarmPreset] = SleepAlarmPreset.defaults { didSet { savePresets() } }

    public private(set) var phase: Phase = .idle { didSet { if phase != oldValue { writeNightMarker() } } }
    public private(set) var activeKind: SleepSessionKind = .overnight
    public private(set) var wakeGuardBlocked: Bool = false
    public private(set) var profile: SleepProfile
    public private(set) var plan: WakePlan? {
        didSet {
            if plan != oldValue {
                publishNight()
                writeNightMarker()
            }
        }
    }
    public private(set) var movement: MovementLog?
    public private(set) var bedtime: Date?
    public private(set) var wakeStarted: Date?
    public private(set) var wakeReason: WakeReason?
    public private(set) var lastNight: NightRecord?
    public private(set) var history: [NightRecord] = []
    /// False while the saved history exists but cannot be read. `history` then has only the nights since the launch.
    @ObservationIgnored private var historyIsLoaded = false
    public private(set) var healthStatus: String?
    /// The nights of Apple Health since the last sync. Empty until then, and on the Mac.
    public private(set) var healthNights: [SleepTrend.Night] = []
    /// The first event tomorrow morning, read when the plan panel opens.
    public private(set) var morningEvent: MorningEvent?
    public private(set) var calendarStatus: String?
    public private(set) var checkingCalendar = false
    /// Scheduled wind-down bedtime reminder date, if any.
    /// True only after the Watch confirms the current plan has an active or scheduled wrist alarm.
    public var watchAlarmArmed: Bool = false
    /// Whether a paired Watch has the Sjel app. Nil where nothing knows it, such as on the Mac.
    public var watchConnected: Bool?
    /// Off when the rated mornings say movement wakes feel worse than predicted cycle ends.
    public var allowEarlyWake: Bool { NightCalibration.earlyWakeHelps(history) ?? true }
    /// Data-driven restlessness thresholds calibrated from rated nights, or defaults when sparse.
    public private(set) var wakeThresholds: WakeThresholds = .default
    /// Headphones-only for this session alone, set by `startNap(headphoneOnly:)`. The saved setting stays unchanged.
    public private(set) var sessionHeadphoneOnly = false
    /// Whether speaker audio is strictly blocked for the current session.
    public var effectiveHeadphoneOnlyWake: Bool { headphoneOnlyWake || sessionHeadphoneOnly }

    public var backupAlarm: (any SleepBackupAlarm)?
    public private(set) var confirmedBackup: SleepBackupSchedule?
    public private(set) var backupError: String?
    public private(set) var armingBackup = false
    /// Called when the night's plan changes, and with nil when the night ends. The iPhone app
    /// forwards it to the Watch.
    public var onNightChange: ((WristNight?) -> Void)?
    /// Called when this side starts the wake, so the Watch can tap the wrist.
    public var onWake: ((WakeReason) -> Void)?
    /// Called when the user stops the night on this side, so the Watch can stop ringing too.
    public var onStopNight: (() -> Void)?
    /// Called on each overnight tick with the dawn light brightness (`DawnRamp`), nil before the ramp.
    public var onDawnLevel: ((Int?) -> Void)?

    /// Nights kept in `nights.json`, newest first.
    public nonisolated static let historyLimit = 120
    /// Dawn: the bed rises from the night level to full over this time.
    public static let dawnSeconds: TimeInterval = 90
    /// Delay before the chime starts after wake begins.
    public static let chimeDelaySeconds: TimeInterval = 15
    /// The chime grows from soft to its loudest over this time.
    public static let escalationSeconds: TimeInterval = 75
    /// The system alarm rings this long after the app's alarm starts, if nobody stops it. It uses
    /// the ringer volume, so it is the loud stage when the media volume is low.
    public static let backupDelay: TimeInterval = 90
    /// When the 520 Hz last-resort tone joins the chime (60 s with the values above).
    public static var lastResortStartSeconds: TimeInterval {
        // Whole seconds: Float(0.6) is a hair above 0.6.
        chimeDelaySeconds + (Double(SoundscapeKernel.lastResortLevel) * escalationSeconds).rounded()
    }

    /// 1...4 escalation stage based on seconds elapsed since `wakeStarted`.
    public func escalationStage(elapsed: TimeInterval) -> Int {
        switch elapsed {
        case ..<Self.chimeDelaySeconds: 1
        case ..<Self.lastResortStartSeconds: 2
        case ..<Self.backupDelay: 3
        default: 4
        }
    }

    private let logStore: NightLogStore
    package var sleepCycleArchiveURL: URL { SleepCycleArchive.fileURL(beside: logStore) }
    package var hasSleepCycleArchive: Bool { FileManager.default.fileExists(atPath: sleepCycleArchiveURL.path) }
    private let nightMarker: NightMarkerStore
    private let defaults: UserDefaults
    private let readMorningEvent: @MainActor (Date, Date) async throws -> MorningEvent?
    private var tickTask: Task<Void, Never>?
    private var hapticTask: Task<Void, Never>?
    private var backupTask: Task<Void, Never>?
    private var backupRequest = UUID()
    private var calendarRequest = UUID()
    private weak var nightPlayer: SoundscapePlayer?
    private let jolts = JoltCounter()
    private var heartSamples: [(date: Date, bpm: Double)] = []
    private var wakeHeartRateRiseBpm: Double?
    #if os(iOS)
    private var hapticEngine: CHHapticEngine?
    #endif
    #if os(iOS) && canImport(CoreMotion)
    private let motion = CMMotionManager()
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    #endif

    public convenience init(logStore: NightLogStore = NightLogStore(), defaults: UserDefaults = .standard,
                            nightMarker: NightMarkerStore = .disabled) {
        self.init(logStore: logStore, defaults: defaults, nightMarker: nightMarker,
                  readMorningEvent: MorningCalendarReader.firstEvent)
    }

    /// The apps pass `NightMarkerStore()`. Tests keep `.disabled`, so a test night never blocks a real install.
    init(logStore: NightLogStore, defaults: UserDefaults, nightMarker: NightMarkerStore = .disabled,
         readMorningEvent: @escaping @MainActor (Date, Date) async throws -> MorningEvent?) {
        self.logStore = logStore
        self.nightMarker = nightMarker
        self.defaults = defaults
        self.readMorningEvent = readMorningEvent
        if defaults === UserDefaults.standard { SoundscapeStorage.checkNotTesting("SleepCycleController with UserDefaults.standard") }
        let stored = defaults.dictionary(forKey: Self.settingsKey) ?? [:]
        wakeHour = stored["wakeHour"] as? Int ?? 7
        wakeMinute = stored["wakeMinute"] as? Int ?? 0
        bedMinutes = stored["bedMinutes"] as? Int
        remindsBedtime = stored["remindsBedtime"] as? Bool ?? false
        windowMinutes = stored["windowMinutes"] as? Int ?? 30
        sound = (stored["sound"] as? String).flatMap(NightSound.init(rawValue:)) ?? .warmRain
        nightLevel = stored["nightLevel"] as? Double ?? 0.35
        windDownMinutes = stored["windDownMinutes"] as? Int ?? 20
        useCalendar = stored["useCalendar"] as? Bool ?? false
        readyMinutes = stored["readyMinutes"] as? Bool == true ? 60 : (stored["readyMinutes"] as? Int ?? 60)
        headphoneOnlyWake = stored["headphoneOnlyWake"] as? Bool ?? false
        napMinutes = stored["napMinutes"] as? Int ?? 25
        if let presetData = defaults.data(forKey: Self.presetsKey),
           let decoded = try? JSONDecoder().decode([SleepAlarmPreset].self, from: presetData),
           !decoded.isEmpty {
            alarmPresets = decoded
        }
        profile = (defaults.data(forKey: Self.profileKey)).flatMap { try? JSONDecoder().decode(SleepProfile.self, from: $0) }
            ?? .standard
        wakeThresholds = NightCalibration.wakeThresholds(from: [])
        // No night runs at launch. A marker left here belongs to one that ended with the app.
        nightMarker.save(nil)
        loadHistory()
    }

    /// Reads the saved history once it can be read, and adds the nights since the launch.
    @discardableResult
    func loadHistory() -> Bool {
        guard !historyIsLoaded else { return true }
        do {
            let saved = try logStore.load(), known = Set(saved.map(\.id))
            history = Array((history.filter { !known.contains($0.id) } + saved).prefix(Self.historyLimit))
            historyIsLoaded = true
        } catch {
            Self.logger.error("Unreadable night history, the file is kept: \(error.localizedDescription)")
            return false
        }
        if bedtime == nil { lastNight = history.first }
        wakeThresholds = NightCalibration.wakeThresholds(from: history)
        return true
    }

    private static let logger = Logger(subsystem: "io.github.larsboes.sjel", category: "files")

    private func saveHistory() {
        if !loadHistory() {
            // Every night counts, so a new one is saved without the old ones. Sync brings back those that it knows.
            guard !history.isEmpty, (try? logStore.moveAside()) != nil else { return }
            historyIsLoaded = true
        }
        try? logStore.save(history)
    }

    // MARK: - Planning

    /// The next time the clock shows the wake time.
    public func usualWake(after now: Date = Date()) -> Date {
        let cal = Calendar.current
        let today = cal.date(bySettingHour: wakeHour, minute: wakeMinute, second: 0, of: now) ?? now
        return today > now ? today : (cal.date(byAdding: .day, value: 1, to: today) ?? today)
    }

    /// The latest wake time: the usual one, or earlier for the first event of the morning.
    public func windowEnd(after now: Date = Date()) -> Date {
        let usual = usualWake(after: now)
        guard useCalendar else { return usual }
        return CalendarWake.latestWake(usual: usual, event: morningEvent, readyMinutes: readyMinutes,
                                       now: now, critical: criticalWakeTonight)
    }

    /// The event that moves the wake time tonight, if it does.
    public func movingEvent(now: Date = Date()) -> MorningEvent? {
        guard useCalendar, let morningEvent, windowEnd(after: now) < usualWake(after: now) else { return nil }
        return morningEvent
    }

    /// Reads the first eligible event. Ignore results from superseded requests.
    public func refreshCalendar(now: Date = Date()) async {
        let request = UUID()
        calendarRequest = request
        checkingCalendar = useCalendar
        defer { if calendarRequest == request { checkingCalendar = false } }
        guard useCalendar else { morningEvent = nil; calendarStatus = nil; return }
        let usual = usualWake(after: now)
        let critical = criticalWakeTonight
        do {
            let event = try await readMorningEvent(
                CalendarWake.earliestEvent(now: now, critical: critical),
                usual.addingTimeInterval(Double(readyMinutes) * 60)
            )
            guard calendarRequest == request, !Task.isCancelled else { return }
            morningEvent = event
            calendarStatus = if event == nil && critical {
                "No calendar event found. Check the latest wake time."
            } else if let event, critical, event.start.addingTimeInterval(-Double(readyMinutes) * 60) <= now {
                "Calendar ready time has passed. Wake now."
            } else { nil }
        } catch {
            guard calendarRequest == request, !Task.isCancelled else { return }
            morningEvent = nil
            calendarStatus = "No calendar access. Allow it in Settings → Privacy → Calendars."
        }
    }

    private func overnightPlan(onset: Date, cycleMinutes: Double, end: Date, critical: Bool) -> WakePlan {
        let window = critical ? Self.criticalWakeWindowMinutes : windowMinutes
        return WakePlan(onset: onset, cycleMinutes: cycleMinutes, windowStart: end.addingTimeInterval(-Double(window) * 60),
                        windowEnd: end, startsAtOpening: critical)
    }

    /// The plan if I fell asleep after the usual latency from now.
    public func previewPlan(now: Date = Date()) -> WakePlan {
        overnightPlan(onset: now.addingTimeInterval(profile.latencyMinutes * 60), cycleMinutes: profile.cycleMinutes,
                      end: windowEnd(after: now), critical: criticalWakeTonight)
    }

    /// Optimal wake times if going to bed now: `now + onsetLatency + N × cycleMinutes`.
    public func optimalWakeOptions(from bedtime: Date = Date()) -> [(cycles: Int, wakeAt: Date, hours: Double)] {
        let onset = bedtime.addingTimeInterval(profile.latencyMinutes * 60)
        return [4, 5, 6].map { cycles in
            let wakeAt = onset.addingTimeInterval(Double(cycles) * profile.cycleMinutes * 60)
            let hours = Double(cycles) * profile.cycleMinutes / 60.0
            return (cycles, wakeAt, hours)
        }
    }

    /// The planned night. An event in the morning can still move the alarm (`windowEnd`).
    public var times: SleepTimes {
        get {
            let wake = wakeHour * 60 + wakeMinute
            return SleepTimes(bed: bedMinutes ?? SleepTimes.bed(for: 5, wake: wake, profile: profile), wake: wake)
        }
        set {
            guard newValue != times else { return }
            bedMinutes = newValue.bed
            (wakeHour, wakeMinute) = newValue.wake.quotientAndRemainder(dividingBy: 60)
            renewBedtimeReminder()
        }
    }

    /// The bedtime of the night that ends with the next alarm. It can be in the past.
    public func plannedBedtime(now: Date = Date()) -> Date {
        usualWake(after: now).addingTimeInterval(-Double(times.length) * 60)
    }

    /// From three hours before bedtime until the alarm, so that a tap at noon does not start a night.
    public func isNearBedtime(_ now: Date = Date()) -> Bool {
        now >= plannedBedtime(now: now).addingTimeInterval(-3 * 3600)
    }

    public func uses(_ preset: SleepAlarmPreset) -> Bool {
        preset.hour == wakeHour && preset.minute == wakeMinute
            && preset.windowMinutes == windowMinutes && preset.headphoneOnlyWake == headphoneOnlyWake
    }

    /// The bedtime moves with the alarm, so the night keeps its length.
    public func applyAlarmPreset(_ preset: SleepAlarmPreset) {
        let wake = preset.hour * 60 + preset.minute, day = 24 * 60
        times = SleepTimes(bed: (wake - times.length + day) % day, wake: wake)
        windowMinutes = preset.windowMinutes
        headphoneOnlyWake = preset.headphoneOnlyWake
    }

    public func saveCurrentAsAlarmPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let idx = alarmPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            alarmPresets[idx].hour = wakeHour
            alarmPresets[idx].minute = wakeMinute
            alarmPresets[idx].windowMinutes = windowMinutes
            alarmPresets[idx].headphoneOnlyWake = headphoneOnlyWake
        } else {
            alarmPresets.append(
                SleepAlarmPreset(
                    name: trimmed,
                    hour: wakeHour,
                    minute: wakeMinute,
                    windowMinutes: windowMinutes,
                    headphoneOnlyWake: headphoneOnlyWake
                )
            )
        }
    }

    public func deleteAlarmPreset(_ preset: SleepAlarmPreset) {
        alarmPresets.removeAll { $0.id == preset.id }
    }

    private static let bedtimeReminderID = "io.github.larsboes.sjel.bedtime-reminder"

    /// Turning it on asks for notifications once. Without them it stays off and says why.
    public func setRemindsBedtime(_ on: Bool) async {
        reminderProblem = nil
        guard on else {
            clearBedtimeReminder()
            remindsBedtime = false
            return
        }
        SoundscapeStorage.checkNotTesting("UserNotifications")
        #if canImport(UserNotifications)
        guard (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true else {
            reminderProblem = "Allow notifications for Sjel in Settings."
            return
        }
        remindsBedtime = true
        renewBedtimeReminder()
        #endif
    }

    /// The evening reminder, `windDownMinutes` before bed.
    public var reminderMinutes: Int { (times.bed - windDownMinutes + 24 * 60) % (24 * 60) }

    /// Sets the evening reminder for the current times. It repeats each day.
    public func renewBedtimeReminder() {
        guard remindsBedtime, phase == .idle || phase == .morning else { return }
        #if canImport(UserNotifications)
        let content = UNMutableNotificationContent()
        content.title = "Time to wind down"
        let clock = { (minutes: Int) in String(format: "%02d:%02d", minutes / 60, minutes % 60) }
        content.body = "In bed by \(clock(times.bed)), up by \(clock(times.wake))."
        content.sound = .default
        let at = DateComponents(hour: reminderMinutes / 60, minute: reminderMinutes % 60)
        // The same identifier replaces the reminder from before.
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: Self.bedtimeReminderID, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: at, repeats: true)))
        #endif
    }

    private func clearBedtimeReminder() {
        guard remindsBedtime else { return }
        #if canImport(UserNotifications)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.bedtimeReminderID])
        #endif
    }

    /// Adopts the bedtime from another device. Returns false, and changes nothing, during a night.
    func applySyncedBedtime(_ minutes: Int?) -> Bool {
        guard acceptsSyncedSettings else { return false }
        if minutes != bedMinutes {
            bedMinutes = minutes
            renewBedtimeReminder()
        }
        return true
    }

    /// Reads the last 30 nights and the latest HRV and resting heart rate from Apple Health.
    public func refreshFromHealth(player: SoundscapePlayer) async {
        #if os(iOS) && canImport(HealthKit)
        let reader = HealthKitSleepReader()
        guard reader.isAvailable else {
            healthStatus = "Apple Health is not available on this device."
            return
        }
        do {
            try await reader.requestAuthorization()
        } catch {
            healthStatus = error.localizedDescription
            return
        }
        let nights = await reader.nights(days: 30)
        healthNights = SleepTrend.nights(nights)
        profile = SleepProfile.estimate(from: nights)
        history = NightCalibration.annotate(history, with: nights)
        for index in history.indices.prefix(14) where history[index].needsHeartRise {
            guard let wake = history[index].wake else { continue }
            let id = history[index].id
            let samples = await reader.heartRates(from: wake.addingTimeInterval(-NightCalibration.heartWindow), to: wake)
            // A night can end while Health answers, and then the positions change.
            guard let now = history.firstIndex(where: { $0.id == id }) else { continue }
            history[now] = NightCalibration.annotate(history[now], heart: samples)
        }
        saveHistory()
        lastNight = history.first
        wakeThresholds = NightCalibration.wakeThresholds(from: history)
        // The plan counts latency from the tap on Start Night; the Watch measures it from in bed.
        if let latency = NightCalibration.latencyFromStart(history) { profile.latencyMinutes = latency }
        if let data = try? JSONEncoder().encode(profile) {
            defaults.set(data, forKey: Self.profileKey)
        }
        player.updateHealthSummary(await reader.fetchLatestSummary())
        healthStatus = profile.isPersonal
            ? "\(profile.cyclesMeasured) cycles from \(profile.nights) nights"
            : "Too few staged nights in Apple Health; using 90 min"
        #else
        healthStatus = "Apple Health is on the iPhone."
        #endif
    }

    private var syncedThisLaunch = false

    /// After the first manual sync, read Apple Health again once per launch, so last night's
    /// Watch data reaches the profile and the log without a tap.
    public func refreshFromHealthIfSynced(player: SoundscapePlayer) async {
        guard !syncedThisLaunch, profile.nights > 0 || history.contains(where: { $0.watchOnset != nil }) else { return }
        syncedThisLaunch = true
        let before = healthStatus
        await refreshFromHealth(player: player)
        // A quiet sync keeps the footer on last night; only a manual sync reports its result.
        if profile.nights > 0 { healthStatus = before }
    }

    // MARK: - Night & Naps

    private var activeWindDownMinutes: Int {
        switch activeKind {
        case .overnight: windDownMinutes
        case .powerNap, .timedNap: 2
        case .cycleNap: 5
        }
    }

    public func startNight(player: SoundscapePlayer, now: Date = Date()) {
        guard phase == .idle || phase == .morning, !criticalWakeTonight || !headphoneOnlyWake else { return }
        activeKind = .overnight
        sessionHeadphoneOnly = false
        wakeGuardBlocked = false
        bedtime = now
        movement = MovementLog(start: now)
        jolts.reset()
        heartSamples = []
        wakeHeartRateRiseBpm = nil
        nightLevelSetByHand = false
        wakeStarted = nil
        wakeReason = nil
        phase = .windDown
        // The reminder must not ring in a night that began early. `stop` brings it back.
        clearBedtimeReminder()
        plan = previewPlan(now: now)
        nightPlayer = player

        sound.apply(to: player)
        player.clearTimer()
        player.alarmLevel = 0
        player.levelMultiplier = 1
        player.visualsActive = false
        player.play()

        startMotion()
        armBackupForPlan(now: now)
        if useCalendar {
            checkingCalendar = true
            Task {
                guard bedtime == now else { return }
                await refreshCalendar(now: now)
                guard bedtime == now else { return }
                replanForCalendar(now: Date())
            }
        }
        startTickLoop(player: player)
        if plan?.fixedStart.map({ $0 <= now }) == true { tick(player: player, now: now) }
    }

    /// Starts a power nap, full-cycle nap, or timed nap.
    /// `headphoneOnly` blocks speaker audio for this nap even when the saved setting is off.
    public func startNap(
        kind: SleepSessionKind,
        minutes: Int? = nil,
        headphoneOnly: Bool = false,
        player: SoundscapePlayer,
        now: Date = Date()
    ) {
        guard kind.isNap, phase == .idle || phase == .morning else { return }
        activeKind = kind
        sessionHeadphoneOnly = headphoneOnly
        wakeGuardBlocked = false
        bedtime = now
        movement = MovementLog(start: now)
        jolts.reset()
        heartSamples = []
        wakeHeartRateRiseBpm = nil
        nightLevelSetByHand = false
        wakeStarted = nil
        wakeReason = nil
        phase = .windDown
        let duration = minutes ?? (kind == .powerNap ? 25 : kind == .cycleNap ? Int((profile.cycleMinutes + min(profile.latencyMinutes, 8)).rounded()) : napMinutes)
        plan = NapPlan.make(start: now, kind: kind, profile: profile, durationMinutes: duration)
        nightPlayer = player

        sound.apply(to: player)
        player.clearTimer()
        player.alarmLevel = 0
        player.levelMultiplier = 1
        player.visualsActive = false
        player.play()

        startMotion()
        armBackupForPlan(now: now)
        startTickLoop(player: player)
    }

    /// Wakes a running nap or night when the destination geofence fires.
    public func wakeOnArrival(player: SoundscapePlayer, now: Date = Date()) {
        guard phase == .windDown || phase == .asleep else { return }
        beginWake(reason: .arrival, player: player, now: now)
    }

    private func startTickLoop(player: SoundscapePlayer) {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled else { break }
                self.tick(player: player, now: Date())
            }
        }
    }

    /// Ends the night: stops the sound, logs it and shows the morning view if an alarm rang.
    public func stop(player: SoundscapePlayer, now: Date = Date()) {
        tickTask?.cancel()
        tickTask = nil
        stopWakeHaptics()
        stopMotion()
        queueBackup(nil)

        let minLogSeconds: TimeInterval = activeKind.isNap ? 5 * 60 : 30 * 60
        if let bedtime, let plan, let movement, now.timeIntervalSince(bedtime) > minLogSeconds {
            var record = NightRecord(
                bedtime: bedtime,
                onset: movement.onset(activeEpoch: wakeThresholds.activeEpochJolts) ?? plan.onset,
                windowStart: plan.windowStart,
                windowEnd: plan.windowEnd,
                cycleMinutes: plan.cycleMinutes,
                plannedWake: plan.target,
                wake: wakeStarted,
                reason: wakeReason,
                stoppedAt: now,
                sound: sound,
                movement: movement,
                event: activeKind == .overnight ? movingEvent(now: bedtime) : nil,
                kind: activeKind
            )
            record.wakeHeartRateRiseBpm = wakeHeartRateRiseBpm
            history.insert(record, at: 0)
            history = Array(history.prefix(Self.historyLimit))
            saveHistory()
            lastNight = record
            wakeThresholds = NightCalibration.wakeThresholds(from: history)
        }

        player.stopWakeChime()
        player.pause()
        player.levelMultiplier = 1
        player.visualsActive = true
        wakeGuardBlocked = false
        phase = wakeStarted != nil ? .morning : .idle
        renewBedtimeReminder()
        if activeKind == .overnight {
            calendarRequest = UUID()
            checkingCalendar = false
            criticalWakeTonight = false
        }
        bedtime = nil
        onNightChange?(nil)
        onStopNight?()
    }

    public func dismissMorning() {
        phase = .idle
    }

    /// Saves how the last wake-up felt.
    public func rate(_ feeling: WakeFeeling) {
        guard var record = lastNight else { return }
        record.feeling = feeling
        lastNight = record
        if let i = history.firstIndex(where: { $0.id == record.id }) { history[i] = record }
        saveHistory()
        wakeThresholds = NightCalibration.wakeThresholds(from: history)
    }

    /// Feeds a live Watch heart-rate sample into the active night's restlessness evaluation.
    public func recordHeartRateSample(_ bpm: Double, at date: Date = Date()) {
        guard phase == .windDown || phase == .asleep, bpm.isFinite, bpm > 25, bpm < 220,
              // A restarted Watch session reads and sends its last 20 minutes again.
              !heartSamples.contains(where: { $0.date == date }) else { return }
        heartSamples.append((date: date, bpm: bpm))
        let cutoff = date.addingTimeInterval(-3600)
        if heartSamples.count > 120 {
            heartSamples.removeAll { $0.date < cutoff }
        }
    }

    /// Fresh mornings out of rated mornings, over the last 30 rated.
    public var freshShare: (fresh: Int, rated: Int)? {
        let rated = history.filter { $0.sessionKind == .overnight }.compactMap(\.feeling).prefix(30)
        guard !rated.isEmpty else { return nil }
        return (rated.filter { $0 == .fresh }.count, rated.count)
    }

    /// Average hours slept over the last 14 logged overnight nights.
    public var averageSleptHours: Double? {
        let nights = history.filter { $0.sessionKind == .overnight }.prefix(14)
        guard !nights.isEmpty else { return nil }
        return nights.map(\.sleptHours).reduce(0, +) / Double(nights.count)
    }

    /// Average cycles slept over the last 14 logged overnight nights.
    public var averageCycles: Double? {
        let cycles = history.filter { $0.sessionKind == .overnight }.prefix(14).compactMap(\.cycles)
        guard !cycles.isEmpty else { return nil }
        return cycles.reduce(0, +) / Double(cycles.count)
    }

    /// The calendar answer can arrive after Start Night; move the window if it changed.
    private func replanForCalendar(now: Date) {
        guard activeKind == .overnight, let current = plan, phase == .windDown || phase == .asleep, let bedtime else { return }
        let end = windowEnd(after: bedtime)
        let critical = current.fixedStart != nil
        guard end != current.windowEnd, !critical || end < current.windowEnd else { return }
        plan = overnightPlan(onset: current.onset, cycleMinutes: current.cycleMinutes, end: end, critical: critical)
        armBackupForPlan(now: now)
    }

    private func armBackupForPlan(now: Date) {
        guard let plan, backupAlarm != nil, !effectiveHeadphoneOnlyWake else { return }
        guard let schedule = SleepBackupSchedule.forNight(plan, now: now) else {
            backupError = "Wake deadline passed. No system alarm could be set for that deadline."
            return
        }
        queueBackup(schedule)
    }

    /// Serialize schedule and cancel calls. A stop cannot race a suspended authorization or replan.
    private func queueBackup(_ schedule: SleepBackupSchedule?) {
        guard let backupAlarm else { return }
        let request = UUID()
        backupRequest = request
        let previous = backupTask
        armingBackup = schedule != nil
        backupError = nil
        backupTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            guard let schedule else {
                await backupAlarm.cancel()
                self.confirmedBackup = nil
                return
            }
            guard self.phase == .windDown || self.phase == .asleep || self.phase == .waking else { return }
            do {
                try await backupAlarm.schedule(schedule)
                self.confirmedBackup = schedule
            } catch {
                if self.backupRequest == request { self.backupError = error.localizedDescription }
            }
            if self.backupRequest == request { self.armingBackup = false }
        }
    }

    func tick(player: SoundscapePlayer, now: Date, overrideRouteStatus: AudioRouteStatus? = nil) {
        guard let bedtime, var plan else { return }
        recordMovement(now: now)

        switch phase {
        case .windDown, .asleep:
            let elapsed = now.timeIntervalSince(bedtime)
            let fade = min(1, elapsed / Double(max(1, activeWindDownMinutes) * 60))
            // Ease out so the drop is gentle at first and settles slowly into the night level.
            let eased = 1 - pow(1 - fade, 2)
            let nextLevel = nightLevelSetByHand ? nightLevel : 1 - (1 - nightLevel) * eased
            if abs(nextLevel - player.levelMultiplier) > 0.0005 {
                player.levelMultiplier = nextLevel
            }
            if phase == .windDown && fade >= 1 { phase = .asleep }

            let thresholds = wakeThresholds
            if activeKind == .overnight, let seen = movement?.onset(activeEpoch: thresholds.activeEpochJolts), abs(seen.timeIntervalSince(plan.onset)) > 60 {
                plan = WakePlan(onset: seen, cycleMinutes: plan.cycleMinutes,
                                windowStart: plan.windowStart, windowEnd: plan.windowEnd, startsAtOpening: plan.fixedStart != nil)
                self.plan = plan
            }
            let motionRestless = movement?.isRestless(activeEpoch: thresholds.activeEpochJolts) ?? false
            let heartRestless = HeartTrend.rising(heartSamples, now: now, rise: thresholds.heartRateRiseBpm)
            if let decision = WakeRule.decide(
                now: now,
                plan: plan,
                restless: motionRestless || heartRestless,
                allowEarly: activeKind == .overnight ? allowEarlyWake : true,
                kind: activeKind
            ) {
                let reason: WakeReason = (decision == .movementAtCycleEnd && !motionRestless && heartRestless)
                    ? .wristAtCycleEnd
                    : decision
                beginWake(reason: reason, player: player, now: now, overrideRouteStatus: overrideRouteStatus)
            }
        case .waking:
            guard let wakeStarted else { return }
            let route = overrideRouteStatus ?? player.routeStatus
            if effectiveHeadphoneOnlyWake && !route.isHeadphones {
                wakeGuardBlocked = true
                if player.wakeChimeActive || player.isPlaying {
                    player.stopWakeChime()
                    player.pause()
                }
                return
            }
            wakeGuardBlocked = false
            if !player.isPlaying { player.play() }
            let t = max(0, now.timeIntervalSince(wakeStarted))
            let nextLevel = nightLevel + (1 - nightLevel) * min(1, t / Self.dawnSeconds)
            if abs(nextLevel - player.levelMultiplier) > 0.0005 {
                player.levelMultiplier = nextLevel
            }
            let delay = plan.fixedStart == nil ? Self.chimeDelaySeconds : 0
            if t >= delay {
                if !player.wakeChimeActive { player.startAlarm() }
                let nextAlarm = min(1, (t - delay) / Self.escalationSeconds)
                if abs(nextAlarm - player.alarmLevel) > 0.0005 {
                    player.alarmLevel = nextAlarm
                }
            }
        case .idle, .morning:
            break
        }
        if activeKind == .overnight, phase != .idle, phase != .morning, let current = self.plan {
            onDawnLevel?(DawnRamp.brightness(now: now, target: current.target, waking: phase == .waking))
        }
    }

    /// The Watch saw light sleep at the wrist, or reached the latest wake time first.
    public func wakeFromWrist(_ reason: WakeReason, now: Date = Date()) {
        guard phase == .windDown || phase == .asleep, let player = nightPlayer else { return }
        if let fixedStart = plan?.fixedStart {
            guard now >= fixedStart else { return }
            beginWake(reason: .fixedStart, player: player, now: now, fromWrist: true)
        } else {
            beginWake(reason: reason, player: player, now: now, fromWrist: true)
        }
    }

    private func applyNightLevelNow() {
        guard phase == .windDown || phase == .asleep, let player = nightPlayer else { return }
        nightLevelSetByHand = true
        player.levelMultiplier = nightLevel
    }

    /// The running night or nap, or nil. The install scripts and the other devices read it.
    public var currentNightMarker: NightMarker? {
        let phaseName: String? = switch phase {
        case .windDown: "windDown"
        case .asleep: "asleep"
        case .waking: "waking"
        case .idle, .morning: nil
        }
        guard let phaseName, let bedtime, let plan else { return nil }
        return NightMarker(kind: activeKind.rawValue, phase: phaseName, startedAt: bedtime,
                           endsBy: max(plan.windowEnd, plan.target), device: NightMarkerStore.deviceName)
    }

    /// Keeps the App Group marker that the install scripts read in step with the night.
    private func writeNightMarker() {
        nightMarker.save(currentNightMarker)
    }

    private func publishNight() {
        guard phase == .windDown || phase == .asleep, let plan else { return }
        onNightChange?(WristNight(
            plan: plan,
            allowEarly: activeKind == .overnight ? allowEarlyWake : true,
            thresholds: wakeThresholds
        ))
    }

    func beginWake(
        reason: WakeReason,
        player: SoundscapePlayer,
        now: Date,
        fromWrist: Bool = false,
        overrideRouteStatus: AudioRouteStatus? = nil
    ) {
        if !fromWrist { onWake?(reason) }
        phase = .waking
        wakeReason = reason
        wakeStarted = now
        if let delta = HeartTrend.riseDelta(heartSamples, now: now), delta > 0 {
            wakeHeartRateRiseBpm = delta
        }
        startWakeHaptics()

        let route = overrideRouteStatus ?? player.routeStatus
        if effectiveHeadphoneOnlyWake && !route.isHeadphones {
            wakeGuardBlocked = true
            player.stopWakeChime()
            player.pause()
            return
        }

        wakeGuardBlocked = false
        if !player.isPlaying { player.play() }
        if plan?.fixedStart != nil {
            // Do not replace the two fixed system alarms once the media alarm starts.
            player.startAlarm()
        } else if !effectiveHeadphoneOnlyWake {
            queueBackup(.after(now.addingTimeInterval(Self.backupDelay)))
        }
    }

    // MARK: - Wake Haptics

    private var isRunningTests: Bool {
        NSClassFromString("XCTestCase") != nil
    }

    private func startWakeHaptics() {
        guard !isRunningTests else { return }
        hapticTask?.cancel()
        hapticTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.phase == .waking, let start = self.wakeStarted else { break }
                let elapsed = max(0, Date().timeIntervalSince(start))
                let stage = self.escalationStage(elapsed: elapsed)
                self.fireWakeVibration(stage: stage)
                let intervalSeconds: Double = switch stage {
                case 1: 6.0
                case 2: 3.5
                case 3: 2.0
                default: 1.2
                }
                try? await Task.sleep(for: .seconds(intervalSeconds))
            }
        }
    }

    private func stopWakeHaptics() {
        hapticTask?.cancel()
        hapticTask = nil
        #if os(iOS)
        hapticEngine?.stop()
        hapticEngine = nil
        #endif
    }

    private func fireWakeVibration(stage: Int) {
        #if os(iOS)
        // Always trigger system vibrate so it works even when locked/backgrounded;
        // also play CoreHaptics pulses for crisp, escalating tactile patterns when active.
        if stage >= 2 || hapticEngine == nil {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            if hapticEngine == nil {
                let engine = try CHHapticEngine()
                engine.playsHapticsOnly = true
                try engine.start()
                hapticEngine = engine
            } else {
                try hapticEngine?.start()
            }
            let pulseCount = min(4, stage)
            let intensity = Float(min(1.0, 0.45 + Double(stage) * 0.18))
            let sharpness = Float(min(1.0, 0.3 + Double(stage) * 0.2))
            var events: [CHHapticEvent] = []
            for i in 0..<pulseCount {
                let time = TimeInterval(i) * 0.16
                events.append(CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
                    ],
                    relativeTime: time
                ))
            }
            let pattern = try CHHapticPattern(events: events, parameters: [])
            let player = try hapticEngine?.makePlayer(with: pattern)
            try player?.start(atTime: CHHapticTimeImmediate)
        } catch {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
        #endif
    }

    // MARK: - Movement

    private func recordMovement(now: Date) {
        guard var log = movement else { return }
        let minute = Int(now.timeIntervalSince(log.start) / 60)
        guard minute > log.epochs.count else { return }
        log.append(jolts.take())
        while log.epochs.count < minute { log.append(0) }
        movement = log
    }

    private func startMotion() {
        #if os(iOS) && canImport(CoreMotion)
        guard motion.isAccelerometerAvailable else { return }
        jolts.reset()
        // Samples arrive on a background queue, so 10 Hz all night never wakes the main thread.
        motion.accelerometerUpdateInterval = 0.1
        motion.startAccelerometerUpdates(to: motionQueue, withHandler: Self.joltHandler(jolts, threshold: wakeThresholds.joltThreshold))
        #endif
    }

    #if os(iOS) && canImport(CoreMotion)
    /// Built outside the main actor on purpose. A closure written inside this @MainActor class is
    /// main-actor isolated, and Swift 6 traps when CoreMotion calls it on `motionQueue`.
    nonisolated private static func joltHandler(_ jolts: JoltCounter, threshold: Double) -> CMAccelerometerHandler {
        { data, _ in
            guard let a = data?.acceleration else { return }
            jolts.sample(SIMD3(a.x, a.y, a.z), threshold: threshold)
        }
    }
    #endif

    private func stopMotion() {
        #if os(iOS) && canImport(CoreMotion)
        if motion.isAccelerometerActive { motion.stopAccelerometerUpdates() }
        #endif
    }

    // MARK: - Sync

    /// The plan settings that `SjelSync` shares between devices. Not the armed night.
    public struct SyncedSettings: Codable, Equatable, Sendable {
        public var wakeHour: Int
        public var wakeMinute: Int
        public var windowMinutes: Int
        public var sound: NightSound
        public var nightLevel: Double
        public var windDownMinutes: Int
        public var useCalendar: Bool
        public var readyMinutes: Int
        public var headphoneOnlyWake: Bool
        public var napMinutes: Int
        public var alarmPresets: [SleepAlarmPreset]
    }

    public var syncedSettings: SyncedSettings {
        SyncedSettings(wakeHour: wakeHour, wakeMinute: wakeMinute, windowMinutes: windowMinutes, sound: sound,
                       nightLevel: nightLevel, windDownMinutes: windDownMinutes, useCalendar: useCalendar,
                       readyMinutes: readyMinutes, headphoneOnlyWake: headphoneOnlyWake, napMinutes: napMinutes,
                       alarmPresets: alarmPresets)
    }

    /// True when nothing runs, so settings from another device cannot change tonight's plan.
    public var acceptsSyncedSettings: Bool { phase == .idle || phase == .morning }

    /// Applies settings from another device. Returns false, and changes nothing, during a night.
    @discardableResult
    public func applySyncedSettings(_ settings: SyncedSettings) -> Bool {
        guard acceptsSyncedSettings else { return false }
        guard settings != syncedSettings else { return true }
        wakeHour = settings.wakeHour
        wakeMinute = settings.wakeMinute
        windowMinutes = settings.windowMinutes
        sound = settings.sound
        nightLevel = settings.nightLevel
        windDownMinutes = settings.windDownMinutes
        useCalendar = settings.useCalendar
        readyMinutes = settings.readyMinutes
        headphoneOnlyWake = settings.headphoneOnlyWake
        napMinutes = settings.napMinutes
        if settings.alarmPresets != alarmPresets { alarmPresets = settings.alarmPresets }
        renewBedtimeReminder()
        return true
    }

    /// Adopts the cycle profile that another device measured, for example the iPhone from Apple Health.
    public func applySyncedProfile(_ synced: SleepProfile) {
        guard synced != profile else { return }
        profile = synced
        if let data = try? JSONEncoder().encode(profile) { defaults.set(data, forKey: Self.profileKey) }
    }

    /// Replaces the history with the merged history from all devices (`SjelSync.mergeHistory`).
    public func applySyncedHistory(_ merged: [NightRecord]) {
        guard merged != history else { return }
        history = merged
        saveHistory()
        if bedtime == nil { lastNight = history.first }
        wakeThresholds = NightCalibration.wakeThresholds(from: history)
    }

    // MARK: - Settings

    private static let settingsKey = "soundscape.night.settings"
    private static let profileKey = "soundscape.night.profile"
    private static let presetsKey = "soundscape.night.alarmPresets"

    private func save() {
        var stored: [String: Any] = [
            "wakeHour": wakeHour,
            "wakeMinute": wakeMinute,
            "windowMinutes": windowMinutes,
            "sound": sound.rawValue,
            "nightLevel": nightLevel,
            "windDownMinutes": windDownMinutes,
            "useCalendar": useCalendar,
            "readyMinutes": readyMinutes,
            "headphoneOnlyWake": headphoneOnlyWake,
            "napMinutes": napMinutes,
            "remindsBedtime": remindsBedtime
        ]
        stored["bedMinutes"] = bedMinutes
        defaults.set(stored, forKey: Self.settingsKey)
    }

    private func savePresets() {
        if let data = try? JSONEncoder().encode(alarmPresets) {
            defaults.set(data, forKey: Self.presetsKey)
        }
    }
}

/// Counts accelerometer jolts off the main thread. The main actor takes the count once a minute.
final class JoltCounter: Sendable {
    private struct State {
        var last: SIMD3<Double>?
        var count: UInt16 = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func sample(_ acceleration: SIMD3<Double>, threshold: Double) {
        state.withLock { s in
            if let last = s.last, simd_length(acceleration - last) > threshold { s.count &+= 1 }
            s.last = acceleration
        }
    }

    /// Returns the jolts since the last call and starts a new count.
    func take() -> UInt16 {
        state.withLock { s in
            defer { s.count = 0 }
            return s.count
        }
    }

    func reset() {
        state.withLock { $0 = State() }
    }
}
