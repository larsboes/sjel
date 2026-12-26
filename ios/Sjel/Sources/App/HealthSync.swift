import Foundation
import SoundscapeKit

/// Reads Apple Health for the player and writes the snapshot that the Mac reads from the vault.
@MainActor @Observable
final class HealthSync {
    private(set) var status: String?
    private(set) var syncing = false
    let reader = HealthKitSleepReader()

    func sync(vault: Vault, soundscape: SoundscapePlayer) async {
        guard reader.isAvailable else {
            status = "Apple Health is unavailable on this device."
            return
        }
        syncing = true
        defer { syncing = false }
        do {
            try await reader.requestAuthorization()
            let summary = await reader.fetchLatestSummary()
            if summary.lastSleepHours != nil || summary.hrvMs != nil || summary.restingHeartRate != nil {
                soundscape.updateHealthSummary(summary)
                soundscape.updateBiometrics(heartRateBpm: summary.restingHeartRate, motionCadence: nil)
                if let root = vault.root {
                    await Task.detached(priority: .utility) {
                        _ = try? Vault.withAccess(root: root) { accessibleRoot in
                            let encoder = JSONEncoder()
                            encoder.dateEncodingStrategy = .iso8601
                            let data = try encoder.encode(summary)
                            try VaultFiles.coordinatedWrite(to: accessibleRoot.appending(path: ".smiverk-health.json")) { target in
                                try data.write(to: target, options: .atomic)
                            }
                        }
                    }.value
                }
                status = "Synced to iPhone & iCloud Vault."
            } else {
                status = "No recent Sleep/HRV found. Check this app’s permissions in Health settings."
            }
        } catch {
            status = error.localizedDescription
        }
    }
}
