import Carbon.HIToolbox
import Foundation

/// Registers system-wide macOS hotkeys without requiring Accessibility permissions.
@MainActor
final class GlobalHotkeyManager {
    enum Key {
        case p, a, n

        fileprivate var carbonKeyCode: UInt32 {
            switch self {
            case .p: UInt32(kVK_ANSI_P)
            case .a: UInt32(kVK_ANSI_A)
            case .n: UInt32(kVK_ANSI_N)
            }
        }
    }

    struct Modifiers: OptionSet {
        let rawValue: UInt32
        static let control = Modifiers(rawValue: UInt32(controlKey))
        static let option = Modifiers(rawValue: UInt32(optionKey))
        static let command = Modifiers(rawValue: UInt32(cmdKey))
        static let shift = Modifiers(rawValue: UInt32(shiftKey))
    }

    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var handlerRef: EventHandlerRef?
    private var callbacks: [UInt32: @MainActor () -> Void] = [:]

    func register(id: UInt32, key: Key, modifiers: Modifiers, action: @escaping @MainActor () -> Void) {
        register(id: id, keyCode: key.carbonKeyCode, modifiers: modifiers.rawValue, action: action)
    }

    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void) {
        installHandlerIfNeeded()
        callbacks[id] = action
        let hotKeyID = EventHotKeyID(signature: 0x5742_484B, id: id) // 'WBHK'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr {
            hotKeyRefs.append(ref)
        }
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let userData, let event else { return noErr }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr else { return noErr }
                let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                Task { @MainActor in
                    manager.callbacks[id]?()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &handlerRef
        )
    }

    isolated deinit {
        for ref in hotKeyRefs {
            if let ref { UnregisterEventHotKey(ref) }
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }
}
