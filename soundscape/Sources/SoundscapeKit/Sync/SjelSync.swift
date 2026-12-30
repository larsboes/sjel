import Foundation
import Observation

/// One synced value: canonical JSON and the time a device last changed it.
public struct SyncEntry: Codable, Equatable, Sendable {
    public var updatedAt: Date
    public var json: String

    public init(updatedAt: Date, json: String) {
        self.updatedAt = updatedAt
        self.json = json
    }
}

/// What a device is doing now, shown on the other devices.
public struct SyncLiveStatus: Codable, Equatable, Sendable {
    public var mode: SoundscapeMode
    public var isPlaying: Bool
    public var sessionEndDate: Date?
    /// Set while a night or nap runs on that device.
    public var night: NightMarker?
    /// The name of the own sound that plays in place of `mode`.
    public var ownTitle: String?

    public init(mode: SoundscapeMode, isPlaying: Bool, sessionEndDate: Date? = nil, night: NightMarker? = nil,
                ownTitle: String? = nil) {
        self.mode = mode
        self.isPlaying = isPlaying
        self.sessionEndDate = sessionEndDate
        self.night = night
        self.ownTitle = ownTitle
    }
}

/// The file one device writes. Each device writes only its own file, so iCloud never has to
/// resolve two writers of one file.
public struct SyncFile: Codable, Equatable, Sendable {
    public static let version = 1
    public var version = SyncFile.version
    public var deviceID: String
    public var device: String
    public var writtenAt: Date
    public var entries: [String: SyncEntry]
    public var live: SyncLiveStatus?

    public init(deviceID: String, device: String, writtenAt: Date, entries: [String: SyncEntry] = [:],
                live: SyncLiveStatus? = nil) {
        self.deviceID = deviceID
        self.device = device
        self.writtenAt = writtenAt
        self.entries = entries
        self.live = live
    }
}

/// Moves `SyncFile`s between devices. `SyncFolderTransport` is the one in use; an iCloud
/// key-value transport would need a provisioning profile for the Mac app.
public protocol SyncTransport: Sendable {
    func readAll() throws -> [SyncFile]
    func write(_ file: SyncFile) throws
    func readAllAsync() async throws -> [SyncFile]
    func writeAsync(_ file: SyncFile) async throws
}

public extension SyncTransport {
    func readAllAsync() async throws -> [SyncFile] {
        try await Task.detached(priority: .utility) { try self.readAll() }.value
    }

    func writeAsync(_ file: SyncFile) async throws {
        try await Task.detached(priority: .utility) { try self.write(file) }.value
    }
}

/// How two devices' copies of one key combine.
public enum SyncMerge: Sendable {
    /// The later change wins.
    case latest
    /// Both sides are kept: `combine(local, remote)` must be commutative and idempotent, so all
    /// devices reach the same value whatever order they read in.
    case union(@Sendable (String, String) -> String?)
}

/// One kind of state that syncs. `read` returns the local canonical JSON. `apply` adopts a value
/// and returns false to defer it, for example during a night.
@MainActor
public struct SyncDomain {
    public let key: String
    public let merge: SyncMerge
    public let read: () -> String?
    public let apply: (String) -> Bool

    public init(key: String, merge: SyncMerge = .latest, read: @escaping () -> String?, apply: @escaping (String) -> Bool) {
        self.key = key
        self.merge = merge
        self.read = read
        self.apply = apply
    }
}

/// The merge step, free of I/O so tests can drive it.
@MainActor
public enum SyncEngine {
    /// Returns this device's next file. Calls `apply` on domains whose value changed elsewhere.
    public static func step(own: SyncFile, remotes: [SyncFile], domains: [SyncDomain], now: Date) -> SyncFile {
        var next = own
        for domain in domains {
            guard let local = domain.read() else { continue }
            let theirs = remotes.compactMap { $0.entries[domain.key] }.filter { $0.json != local }
            var entry = own.entries[domain.key] ?? SyncEntry(
                // The first device to sync a key seeds it. A device that joins later adopts that value.
                updatedAt: theirs.isEmpty ? now : .distantPast, json: local)
            if entry.json != local { entry = SyncEntry(updatedAt: now, json: local) }
            switch domain.merge {
            case .latest:
                if let newest = theirs.max(by: { $0.updatedAt < $1.updatedAt }), newest.updatedAt > entry.updatedAt,
                   domain.apply(newest.json) {
                    entry = newest
                }
            case .union(let combine):
                var combined = entry.json
                for remote in theirs {
                    combined = combine(combined, remote.json) ?? combined
                }
                if combined != entry.json, domain.apply(combined) {
                    let latest = theirs.map(\.updatedAt).max() ?? entry.updatedAt
                    entry = SyncEntry(updatedAt: max(entry.updatedAt, latest), json: combined)
                }
            }
            next.entries[domain.key] = entry
        }
        return next
    }
}

/// Keeps Soundscape and sleep state in step across the Mac and iPhone. Each device writes its own
/// file; see `SyncFolderTransport`.
@MainActor
@Observable
public final class SjelSync {
    public private(set) var lastSync: Date?
    public private(set) var lastError: String?
    /// The other devices' live status, newest first.
    public private(set) var others: [SyncFile] = []

    private let transport: SyncTransport
    private let domains: [SyncDomain]
    private let live: () -> SyncLiveStatus?
    private let deviceID: String
    private var own: SyncFile?
    private var timer: Task<Void, Never>?
    private var activeSyncTask: Task<Void, Never>?

    public var isRunning: Bool { timer != nil }

    public static let interval: Duration = .seconds(60)
    /// A device that has not written for this long is not shown as playing. A playing device
    /// rewrites its file after half of this. A night needs no rewrites: its marker has an end.
    public static let liveLifetime: TimeInterval = 15 * 60
    private static let deviceIDKey = "sjel.sync.deviceID"

    public init(transport: SyncTransport, domains: [SyncDomain], defaults: UserDefaults = .standard,
                live: @escaping () -> SyncLiveStatus?) {
        if defaults === UserDefaults.standard { SoundscapeStorage.checkNotTesting("SjelSync with UserDefaults.standard") }
        self.transport = transport
        self.domains = domains
        self.live = live
        if let saved = defaults.string(forKey: Self.deviceIDKey) {
            deviceID = saved
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: Self.deviceIDKey)
        }
    }

    /// Syncs now, then every `interval` until `stop`.
    public func start() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncAsync()
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    /// Triggers one background-I/O sync without blocking `@MainActor`.
    public func scheduleSync(now: Date = Date()) {
        Task { [weak self] in
            await self?.syncAsync(now: now)
        }
    }

    /// Runs `NSFileCoordinator` / `FileManager` I/O off `@MainActor` so iCloud Drive stalls never freeze UI.
    public func syncAsync(now: Date = Date()) async {
        let previous = activeSyncTask
        let task = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            do {
                let result = self.step(files: try await self.transport.readAllAsync(), now: now)
                if result.writes { try await self.transport.writeAsync(result.next) }
                self.finish(result, now: now)
            } catch {
                self.lastError = error.localizedDescription
            }
        }
        activeSyncTask = task
        await task.value
    }

    /// The other devices that wrote recently and play or run a night now.
    public func activeElsewhere(now: Date = Date()) -> [(device: String, status: SyncLiveStatus)] {
        others.compactMap { file in
            guard let status = file.live, now.timeIntervalSince(file.writtenAt) < Self.liveLifetime
                    || status.night?.isCurrent(at: now) == true,
                  status.isPlaying || status.night != nil else { return nil }
            return (file.device, status)
        }
    }

    public func sync(now: Date = Date()) {
        do {
            let result = step(files: try transport.readAll(), now: now)
            if result.writes { try transport.write(result.next) }
            finish(result, now: now)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private struct Step {
        let next: SyncFile
        let remotes: [SyncFile]
        let writes: Bool
    }

    private func step(files: [SyncFile], now: Date) -> Step {
        let remotes = files.filter { $0.deviceID != deviceID && $0.version == SyncFile.version }
        let start = own ?? files.first { $0.deviceID == deviceID }
            ?? SyncFile(deviceID: deviceID, device: NightMarkerStore.deviceName, writtenAt: now)
        var next = SyncEngine.step(own: start, remotes: remotes, domains: domains, now: now)
        next.live = live()
        let heartbeat = next.live?.isPlaying == true && next.live?.night == nil
            && now.timeIntervalSince(start.writtenAt) > Self.liveLifetime / 2
        let writes = next.entries != start.entries || next.live != start.live || own == nil || heartbeat
        if writes { next.writtenAt = now }
        return Step(next: next, remotes: remotes, writes: writes)
    }

    private func finish(_ step: Step, now: Date) {
        own = step.next
        others = step.remotes.sorted { $0.writtenAt > $1.writtenAt }
        lastSync = now
        lastError = nil
    }
}
