import Foundation

/// The Soundscape and sleep state that `SjelSync` shares. Per-device choices stay local:
/// volume, output route, dawn light, Dim and Always On, and anything armed for tonight.
@MainActor
public enum SoundscapeSyncDomains {
    public static func all(player: SoundscapePlayer, night: SleepCycleController) -> [SyncDomain] {
        [
            // A value that cannot be read is nil, so the step skips it and the other device keeps its copy.
            domain("soundscape.presets", { player.loadPresets() ? player.customPresets : nil }) { player.replaceCustomPresets($0); return true },
            domain("soundscape.profile", { player.loadProfile() ? player.personalProfile : nil }) { player.replacePersonalProfile($0); return true },
            domain("soundscape.pinned", { player.pinnedModes }) { (modes: [SoundscapeMode]) in
                if modes != player.pinnedModes { player.pinnedModes = modes }
                return true
            },
            domain("sleep.settings", { night.syncedSettings }) { night.applySyncedSettings($0) },
            // Its own key: an app from before the bedtime would drop it from the settings.
            domain("sleep.bedtime", { SyncedBedtime(minutes: night.bedMinutes) }) { night.applySyncedBedtime($0.minutes) },
            domain("sleep.profile", { night.profile }) { night.applySyncedProfile($0); return true },
            SyncDomain(key: "sleep.history", merge: .union(mergeHistory),
                       read: { night.loadHistory() ? encode(night.history) : nil },
                       apply: { json in
                           guard let records = decode([NightRecord].self, json) else { return false }
                           night.applySyncedHistory(records)
                           return true
                       })
        ]
    }

    /// A device without a bedtime says so. The sync skips a value that is nil, and then the device would never get one.
    private struct SyncedBedtime: Codable { var minutes: Int? }

    public static func live(player: SoundscapePlayer, night: SleepCycleController) -> SyncLiveStatus {
        SyncLiveStatus(mode: player.mode, isPlaying: player.isPlaying,
                       sessionEndDate: player.isPlaying ? player.sessionEndDate : nil,
                       night: night.currentNightMarker,
                       ownTitle: player.isOwnSound ? player.soundTitle : nil)
    }

    /// Union by record ID, newest first, capped at `SleepCycleController.historyLimit`.
    /// For one ID on both sides, the record with more facts wins (a rating, Watch data); equal
    /// records fall back to the larger JSON, so every device picks the same one.
    nonisolated static func mergeHistory(_ a: String, _ b: String) -> String? {
        guard let left = decode([NightRecord].self, a), let right = decode([NightRecord].self, b) else { return nil }
        var byID: [UUID: NightRecord] = [:]
        for record in left + right {
            guard let existing = byID[record.id] else {
                byID[record.id] = record
                continue
            }
            byID[record.id] = preferred(existing, record)
        }
        let merged = byID.values.sorted { ($0.bedtime, $0.id.uuidString) > ($1.bedtime, $1.id.uuidString) }
        return encode(Array(merged.prefix(SleepCycleController.historyLimit)))
    }

    nonisolated private static func preferred(_ a: NightRecord, _ b: NightRecord) -> NightRecord {
        func facts(_ r: NightRecord) -> Int {
            [r.feeling != nil, r.watchOnset != nil, r.stageAtWake != nil, r.wakeHeartRateRiseBpm != nil, r.event != nil]
                .filter { $0 }.count
        }
        if facts(a) != facts(b) { return facts(a) > facts(b) ? a : b }
        return (encode(a) ?? "") >= (encode(b) ?? "") ? a : b
    }

    private static func domain<Value: Codable>(_ key: String, _ read: @escaping () -> Value?,
                                               apply: @escaping (Value) -> Bool) -> SyncDomain {
        SyncDomain(key: key, read: { read().flatMap { encode($0) } }, apply: { json in decode(Value.self, json).map(apply) ?? false })
    }

    nonisolated static func encode<Value: Encodable>(_ value: Value) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) }
    }

    nonisolated static func decode<Value: Decodable>(_ type: Value.Type, _ json: String) -> Value? {
        try? JSONDecoder().decode(type, from: Data(json.utf8))
    }
}
