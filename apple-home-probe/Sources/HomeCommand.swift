import HomeKit
import UIKit

@MainActor
final class HomeCommandDelegate: UIResponder, UIApplicationDelegate {
    private var runner: HomeCommandRunner?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        if let marker = arguments.firstIndex(of: "--home-cli") {
            let runner = HomeCommandRunner(arguments: Array(arguments.dropFirst(marker + 1)))
            self.runner = runner
            runner.start()
        }
        return true
    }
}

@MainActor
private final class HomeCommandRunner {
    private let arguments: [String]
    private lazy var access = HomeAccess { [weak self] in self?.checkReady($0) }
    private var executing = false
    private var loadTimeout: Task<Void, Never>?

    init(arguments: [String]) {
        self.arguments = arguments
    }

    func start() {
        do {
            if let data = try localShortcut() {
                finish(["ok": true, "result": shortcutResult(data)])
            }
        } catch let error as CommandError {
            finish(error: error.message)
        } catch {
            finish(error: error.localizedDescription)
        }

        loadTimeout = Task {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            finish(error: "Apple Home did not load. Open the app and grant it Home access first.")
        }
        access.inspect()
    }

    private func localShortcut() throws -> Data? {
        guard let command = arguments.first else { return nil }
        switch (command, arguments.count) {
        case ("export-link-shortcut", 2):
            return try ShortcutFile.openPage(arguments[1])
        case ("export-ha-summary-shortcut", 2):
            return try ShortcutFile.homeAssistantSummary(arguments[1])
        case ("export-save-reel-shortcut", 3):
            return try ShortcutFile.saveReel(bundle: arguments[1], team: arguments[2])
        case ("export-save-quote-shortcut", 3):
            return try ShortcutFile.saveQuote(bundle: arguments[1], team: arguments[2])
        case ("export-link-shortcut", _), ("export-ha-summary-shortcut", _),
             ("export-save-reel-shortcut", _), ("export-save-quote-shortcut", _):
            throw CommandError("Invalid arguments for \(command); see ./home --help.")
        default:
            return nil
        }
    }

    private func checkReady(_ state: HomeAccess.State) {
        guard !executing else { return }
        if case .denied = state {
            finish(error: "Apple Home access was not granted. Open the app to check permission.")
        }
        guard case .ready(let homes) = state else { return }
        executing = true
        loadTimeout?.cancel()
        Task {
            do {
                let result = try await execute(homes: homes)
                finish(["ok": true, "result": result])
            } catch let error as CommandError {
                finish(error: error.message)
            } catch {
                finish(error: error.localizedDescription)
            }
        }
    }

    private func execute(homes: [HMHome]) async throws -> Any {
        var args = arguments
        let apply = args.last == "--apply"
        if apply { args.removeLast() }
        guard let command = args.first else { throw CommandError("Specify a command; see ./home --help.") }
        if command == "homes", args.count == 1, !apply {
            return homes.map { home in
                var info = item(home.uniqueIdentifier, home.name)
                info["hubState"] = switch home.homeHubState {
                case .connected: "connected"
                case .disconnected: "disconnected"
                case .notAvailable: "notAvailable"
                @unknown default: "unknown"
                }
                return info
            }
        }
        guard args.count >= 2 else { throw CommandError("This command requires a home UUID.") }
        let home = try match(args[1], in: homes, by: \.uniqueIdentifier, label: "home")

        func require(_ count: Int, write: Bool = false) throws {
            guard args.count == count, write || !apply else {
                throw CommandError("Invalid arguments for \(command); see ./home --help.")
            }
        }

        switch command {
        case "rooms":
            try require(2)
            return home.rooms.map { item($0.uniqueIdentifier, $0.name) }
        case "accessories":
            try require(2)
            return home.accessories.sorted { $0.name < $1.name }.map { accessory -> [String: Any] in
                [
                    "id": accessory.uniqueIdentifier.uuidString, "name": accessory.name,
                    "room": accessory.room?.name as Any? ?? NSNull(), "reachable": accessory.isReachable,
                    "services": accessory.services.map { service in
                        [
                            "name": service.name,
                            "characteristics": service.characteristics.map { characteristic in
                                [
                                    "id": characteristic.uniqueIdentifier.uuidString,
                                    "name": characteristic.localizedDescription,
                                    "type": characteristic.characteristicType,
                                    "readable": characteristic.properties.contains(HMCharacteristicPropertyReadable),
                                    "writable": characteristic.properties.contains(HMCharacteristicPropertyWritable),
                                ] as [String: Any]
                            },
                        ] as [String: Any]
                    },
                ]
            }
        case "scenes":
            try require(2)
            return home.actionSets.map { item($0.uniqueIdentifier, $0.name) }
        case "scene", "run", "export-scene-shortcut":
            try require(command == "export-scene-shortcut" ? 5 : 3, write: command == "run")
            let scene = try match(args[2], in: home.actionSets, by: \.uniqueIdentifier, label: "scene")
            if command == "export-scene-shortcut" {
                guard let modelHome = UUID(uuidString: args[3]), let modelScene = UUID(uuidString: args[4]) else {
                    throw CommandError("Shortcuts requires the Home app's model UUIDs.")
                }
                return shortcutResult(try SceneShortcut.encode(home: modelHome, scene: modelScene))
            }
            let info = describe(scene)
            if command == "scene" { return info }
            return try await change(command, details: info, apply: apply) { try await home.executeActionSet(scene) }
        case "read", "write":
            try require(command == "read" ? 3 : 4, write: command == "write")
            let characteristic = try self.characteristic(args[2], in: home)
            if command == "read" {
                guard characteristic.properties.contains(HMCharacteristicPropertyReadable) else {
                    throw CommandError("HomeKit marks this characteristic as not readable.")
                }
                try await characteristic.readValue()
                return description(characteristic, value: jsonValue(characteristic.value))
            }
            let value = try writableValue(args[3], for: characteristic)
            return try await change(command, details: description(characteristic, value: value), apply: apply) {
                try await characteristic.writeValue(value)
            }
        case "create-room", "create-scene":
            try require(3, write: true)
            let name = try nonempty(args[2])
            guard apply else { return ["applied": false, "operation": command, "name": name] as [String: Any] }
            if command == "create-room" {
                let room: HMRoom = try await created { home.addRoom(withName: name, completionHandler: $0) }
                return ["applied": true, "room": item(room.uniqueIdentifier, room.name)] as [String: Any]
            }
            let scene: HMActionSet = try await created { home.addActionSet(withName: name, completionHandler: $0) }
            return ["applied": true, "scene": describe(scene)] as [String: Any]
        case "rename-room", "rename-accessory", "rename-scene":
            try require(4, write: true)
            let name = try nonempty(args[3])
            if command == "rename-room" {
                let room = try match(args[2], in: home.rooms, by: \.uniqueIdentifier, label: "room")
                return try await change(command, details: rename(room.name, to: name), apply: apply) {
                    try await room.updateName(name)
                }
            }
            if command == "rename-accessory" {
                let accessory = try match(args[2], in: home.accessories, by: \.uniqueIdentifier, label: "accessory")
                return try await change(command, details: rename(accessory.name, to: name), apply: apply) {
                    try await accessory.updateName(name)
                }
            }
            let scene = try match(args[2], in: home.actionSets, by: \.uniqueIdentifier, label: "scene")
            return try await change(command, details: rename(scene.name, to: name), apply: apply) {
                try await scene.updateName(name)
            }
        case "move-accessory":
            try require(4, write: true)
            let accessory = try match(args[2], in: home.accessories, by: \.uniqueIdentifier, label: "accessory")
            let room = try match(args[3], in: home.rooms, by: \.uniqueIdentifier, label: "room")
            return try await change(command, details: ["accessory": accessory.name, "room": room.name], apply: apply) {
                try await home.assignAccessory(accessory, to: room)
            }
        case "set-scene-action":
            try require(5, write: true)
            let scene = try match(args[2], in: home.actionSets, by: \.uniqueIdentifier, label: "scene")
            let characteristic = try self.characteristic(args[3], in: home)
            let value = try writableValue(args[4], for: characteristic)
            let actions = scene.actions.compactMap { $0 as? HMCharacteristicWriteAction<NSCopying> }
                .filter { $0.characteristic.uniqueIdentifier == characteristic.uniqueIdentifier }
            guard actions.count <= 1 else { throw CommandError("Multiple scene actions target this characteristic.") }
            var details = description(characteristic, value: value)
            details["scene"] = scene.name
            if let action = actions.first { details["previousValue"] = jsonValue(action.targetValue) }
            return try await change(command, details: details, apply: apply) {
                if let action = actions.first {
                    try await action.updateTargetValue(value)
                } else {
                    let action = HMCharacteristicWriteAction<NSCopying>(characteristic: characteristic, targetValue: value)
                    try await scene.addAction(action)
                }
            }
        case "remove-scene-action":
            try require(4, write: true)
            let scene = try match(args[2], in: home.actionSets, by: \.uniqueIdentifier, label: "scene")
            let action = try match(args[3], in: Array(scene.actions), by: \.uniqueIdentifier, label: "scene action")
            return try await change(command, details: ["scene": scene.name, "action": describe(action)], apply: apply) {
                try await scene.removeAction(action)
            }
        case "remove-scene":
            try require(3, write: true)
            let scene = try match(args[2], in: home.actionSets, by: \.uniqueIdentifier, label: "scene")
            guard !home.triggers.contains(where: { $0.actionSets.contains(scene) }) else {
                throw CommandError("This scene is used by an automation. Unlink it before removing it.")
            }
            return try await change(command, details: describe(scene), apply: apply) { try await home.removeActionSet(scene) }
        case "remove-room":
            try require(3, write: true)
            let room = try match(args[2], in: home.rooms, by: \.uniqueIdentifier, label: "room")
            guard room.accessories.isEmpty else {
                throw CommandError("Move the room's accessories before removing it.")
            }
            return try await change(command, details: item(room.uniqueIdentifier, room.name), apply: apply) {
                try await home.removeRoom(room)
            }
        case "automations":
            try require(2)
            return home.triggers.map(describe)
        case "automation", "enable-automation", "link-scene", "unlink-scene":
            try require(command == "automation" ? 3 : 4, write: command != "automation")
            let trigger = try match(args[2], in: home.triggers, by: \.uniqueIdentifier, label: "automation")
            switch command {
            case "automation": return describe(trigger)
            case "enable-automation":
                guard let enabled = Bool(args[3]) else { throw CommandError("Specify true or false.") }
                return try await change(command, details: ["automation": trigger.name, "enabled": enabled], apply: apply) {
                    try await trigger.enable(enabled)
                }
            default:
                let scene = try match(args[3], in: home.actionSets, by: \.uniqueIdentifier, label: "scene")
                return try await change(command, details: ["automation": trigger.name, "scene": scene.name], apply: apply) {
                    if command == "link-scene" { try await trigger.addActionSet(scene) }
                    else { try await trigger.removeActionSet(scene) }
                }
            }
        default:
            throw CommandError("Unknown command; see ./home --help.")
        }
    }

    private func created<T: Sendable>(
        _ start: (@escaping @Sendable (T?, Error?) -> Void) -> Void
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            start { value, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let value {
                    continuation.resume(returning: value)
                } else {
                    continuation.resume(throwing: CommandError("HomeKit returned no created item."))
                }
            }
        }
    }

    private func change(
        _ operation: String, details: [String: Any], apply: Bool, perform: () async throws -> Void
    ) async throws -> [String: Any] {
        if apply { try await perform() }
        return ["applied": apply, "operation": operation, "details": details]
    }

    private func match<T>(_ id: String, in items: [T], by key: KeyPath<T, UUID>, label: String) throws -> T {
        guard let uuid = UUID(uuidString: id), let item = items.first(where: { $0[keyPath: key] == uuid }) else {
            throw CommandError("No matching \(label) UUID.")
        }
        return item
    }

    private func characteristic(_ id: String, in home: HMHome) throws -> HMCharacteristic {
        try match(id, in: home.accessories.flatMap(\.services).flatMap(\.characteristics),
                  by: \.uniqueIdentifier, label: "characteristic")
    }

    private func writableValue(_ text: String, for characteristic: HMCharacteristic) throws -> NSCopying {
        guard characteristic.properties.contains(HMCharacteristicPropertyWritable) else {
            throw CommandError("HomeKit marks this characteristic as not writable.")
        }
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed),
              value is NSNumber || value is NSString, let copyable = value as? NSCopying else {
            throw CommandError("Specify a JSON scalar: true, false, a number, or a quoted string.")
        }
        return copyable
    }

    private func nonempty(_ name: String) throws -> String {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CommandError("The name must not be empty.")
        }
        return name
    }

    private func item(_ id: UUID, _ name: String) -> [String: String] {
        ["id": id.uuidString, "name": name]
    }

    private func rename(_ from: String, to: String) -> [String: Any] {
        ["from": from, "to": to]
    }

    private func describe(_ trigger: HMTrigger) -> [String: Any] {
        [
            "id": trigger.uniqueIdentifier.uuidString, "name": trigger.name,
            "enabled": trigger.isEnabled, "scenes": trigger.actionSets.map { item($0.uniqueIdentifier, $0.name) },
        ]
    }

    private func describe(_ scene: HMActionSet) -> [String: Any] {
        [
            "id": scene.uniqueIdentifier.uuidString, "name": scene.name,
            "actions": scene.actions.map(describe).sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") },
        ]
    }

    private func describe(_ action: HMAction) -> [String: Any] {
        guard let write = action as? HMCharacteristicWriteAction<NSCopying> else {
            return ["id": action.uniqueIdentifier.uuidString, "type": "unsupported"]
        }
        var result = description(write.characteristic, value: jsonValue(write.targetValue))
        result["id"] = action.uniqueIdentifier.uuidString
        return result
    }

    private func description(_ characteristic: HMCharacteristic, value: Any) -> [String: Any] {
        [
            "characteristic": characteristic.uniqueIdentifier.uuidString,
            "accessory": characteristic.service?.accessory?.name ?? "Unknown accessory",
            "name": characteristic.localizedDescription,
            "type": characteristic.characteristicType,
            "value": value,
        ]
    }

    private func shortcutResult(_ data: Data) -> [String: Any] {
        ["signed": false, "shortcutBase64": data.base64EncodedString()]
    }

    private func jsonValue(_ value: Any?) -> Any {
        guard let value, JSONSerialization.isValidJSONObject([value]) else { return NSNull() }
        return value
    }

    private func finish(error: String) -> Never {
        finish(["ok": false, "error": error], status: EXIT_FAILURE)
    }

    private func finish(_ report: [String: Any], status: Int32 = EXIT_SUCCESS) -> Never {
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data([0x0A]))
        }
        exit(status)
    }
}

private struct CommandError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
