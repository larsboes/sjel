import HomeKit
import SwiftUI

@main
struct AppleHomeProbeApp: App {
    @UIApplicationDelegateAdaptor(HomeCommandDelegate.self) private var commandDelegate
    @StateObject private var probe = HomeProbe()

    var body: some Scene {
        WindowGroup("Apple Home Probe") {
            VStack(alignment: .leading, spacing: 12) {
                Button("Inspect Apple Home", action: probe.inspect)
                ScrollView {
                    Text(probe.report)
                        .monospaced()
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
    }
}

@MainActor
private final class HomeProbe: ObservableObject {
    @Published private(set) var report = "Read-only view. Nothing is read until you click Inspect Apple Home."
    private lazy var access = HomeAccess { [weak self] in self?.updateReport($0) }

    func inspect() { access.inspect() }

    private func updateReport(_ state: HomeAccess.State) {
        switch state {
        case .waitingForPermission: report = "Waiting for Apple Home access…"
        case .waitingForHomes: report = "Waiting for Apple Home to load…"
        case .denied: report = "Apple Home access was not granted. Check Home access in System Settings."
        case .ready(let homes):
            report = homes.isEmpty
                ? "Apple Home returned no homes."
                : homes.map(describe).joined(separator: "\n\n")
        }
    }

    private func describe(_ home: HMHome) -> String {
        let rooms = home.rooms.map(\.name).sorted()
        let scenes = home.actionSets.sorted { $0.name < $1.name }
        return ([
            home.name,
            "Rooms (\(rooms.count))",
        ] + rooms.map { "  \($0)" } + [
            "Scenes (\(scenes.count))",
        ] + scenes.flatMap { scene in
            ["  \(scene.name)"] + scene.actions.map(describe).sorted().map { "    \($0)" }
        }).joined(separator: "\n")
    }

    private func describe(_ action: HMAction) -> String {
        guard let write = action as? HMCharacteristicWriteAction<NSCopying> else {
            return "Action not described by this probe"
        }

        let characteristic = write.characteristic
        let accessory = characteristic.service?.accessory?.name
            ?? characteristic.service?.name
            ?? "Unknown accessory"

        if characteristic.characteristicType == HMCharacteristicTypePowerState,
           let power = write.targetValue as? NSNumber {
            return "\(accessory): \(power.boolValue ? "Turn on" : "Turn off")"
        }
        return "\(accessory): \(characteristic.localizedDescription)"
    }
}
