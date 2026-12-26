#if os(iOS) && canImport(HomeKit)
import HomeKit
import SwiftUI

/// The bedroom dawn light: a dimmable HomeKit light that follows `DawnRamp` during the night.
/// HomeKit asks for access only when the user opens the picker; until then nothing loads.
/// API: HomeKit `HMHomeManager`, `HMCharacteristic.writeValue`.
@MainActor @Observable
public final class DawnLight: NSObject, @preconcurrency HMHomeManagerDelegate {
    public static let shared = DawnLight()

    public struct Light: Identifiable, Hashable, Sendable {
        public let id: UUID
        public let name: String
    }

    public private(set) var lights: [Light] = []
    public private(set) var status: String?
    public private(set) var started = false
    public var selectedID: UUID? {
        didSet { UserDefaults.standard.set(selectedID?.uuidString, forKey: Self.selectionKey) }
    }

    private static let selectionKey = "sjel.dawnLight.service"
    @ObservationIgnored private var manager: HMHomeManager?
    @ObservationIgnored private var lastLevel: Int?
    @ObservationIgnored private var pendingLevel: Int?

    override private init() {
        selectedID = UserDefaults.standard.string(forKey: Self.selectionKey).flatMap(UUID.init(uuidString:))
        super.init()
    }

    /// Loads the homes. The first call shows the HomeKit permission prompt.
    public func start() {
        guard manager == nil else { return }
        started = true
        status = "Loading Home…"
        let manager = HMHomeManager()
        manager.delegate = self
        self.manager = manager
    }

    /// Applies one ramp value. Nil (before the ramp) forgets the last value, so the next night starts fresh.
    /// The light stays on after the night ends.
    public func follow(_ level: Int?) {
        guard selectedID != nil else { return }
        guard let level else { lastLevel = nil; return }
        guard level != lastLevel else { return }
        guard let manager, !manager.homes.isEmpty else {
            pendingLevel = level
            start()
            return
        }
        guard let service = service(in: manager) else {
            status = "The dawn light is no longer in Home."
            return
        }
        let turnOn = lastLevel == nil
        lastLevel = level
        Task {
            do {
                if let brightness = service.characteristics.first(where: { $0.characteristicType == HMCharacteristicTypeBrightness }) {
                    try await brightness.writeValue(level)
                }
                if turnOn, let power = service.characteristics.first(where: { $0.characteristicType == HMCharacteristicTypePowerState }) {
                    try await power.writeValue(true)
                }
            } catch {
                status = "Dawn light: \(error.localizedDescription)"
                lastLevel = nil
            }
        }
    }

    public func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        lights = manager.homes.flatMap { home in
            home.accessories.flatMap { accessory in
                accessory.services.filter(Self.isDimmable).map {
                    Light(id: $0.uniqueIdentifier, name: [home.name, accessory.room?.name, accessory.name]
                        .compactMap { $0 }.joined(separator: " · "))
                }
            }
        }
        status = lights.isEmpty ? "No dimmable light in Home." : nil
        if let pendingLevel {
            self.pendingLevel = nil
            follow(pendingLevel)
        }
    }

    public func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        if !status.contains(.authorized) && status.contains(.determined) {
            self.status = "Allow Home access for Sjel in Settings › Privacy › HomeKit."
        }
    }

    private func service(in manager: HMHomeManager) -> HMService? {
        manager.homes.lazy.flatMap(\.accessories).flatMap(\.services).first { $0.uniqueIdentifier == selectedID }
    }

    private static func isDimmable(_ service: HMService) -> Bool {
        service.serviceType == HMServiceTypeLightbulb
            && service.characteristics.contains { $0.characteristicType == HMCharacteristicTypeBrightness }
    }
}

/// Picks the dawn light in the wake time editor.
package struct DawnLightPicker: View {
    @Bindable var light = DawnLight.shared

    package init() {}

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if light.started {
                Picker("Dawn light", selection: $light.selectedID) {
                    Text("Off").tag(UUID?.none)
                    ForEach(light.lights) { Text($0.name).tag(Optional($0.id)) }
                }
            } else {
                Button(light.selectedID == nil ? "Choose a dawn light…" : "Change the dawn light…") { light.start() }
            }
            Text(light.status ?? "The light rises over the 30 minutes before you wake.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}
#endif
