import AppKit
import Carbon

/// Registers the two global shortcuts with Carbon's
/// RegisterEventHotKey. That API is sandbox-safe and needs no
/// Accessibility or Input Monitoring permission.
final class HotKeyManager {
    enum Action: UInt32 {
        case newSticky = 1
        case fromClipboard = 2
    }

    var onAction: ((Action) -> Void)?

    private var hotKeyRefs: [Action: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?

    /// Registers both shortcuts, replacing any previous registration.
    /// Returns the actions that could not be registered, for example
    /// because another app already owns the combination.
    @discardableResult
    func register(newSticky: Shortcut, fromClipboard: Shortcut) -> [Action] {
        installEventHandlerIfNeeded()
        unregisterAll()
        var failed: [Action] = []
        if !register(shortcut: newSticky, action: .newSticky) {
            failed.append(.newSticky)
        }
        if !register(shortcut: fromClipboard, action: .fromClipboard) {
            failed.append(.fromClipboard)
        }
        return failed
    }

    func unregisterAll() {
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    private func register(shortcut: Shortcut, action: Action) -> Bool {
        // "ST42" as a FourCharCode signature.
        let signature: OSType = 0x5354_3432
        let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &ref
        )
        guard status == noErr, let ref = ref else {
            DiagnosticLog.error(
                "RegisterEventHotKey failed for \(action) with status \(status)"
            )
            return false
        }
        hotKeyRefs[action] = ref
        return true
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPointer = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, userData in
                guard let event = event, let userData = userData else {
                    return OSStatus(eventNotHandledErr)
                }
                var hotKeyID = EventHotKeyID()
                let parameterStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard parameterStatus == noErr,
                      let action = Action(rawValue: hotKeyID.id) else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<HotKeyManager>
                    .fromOpaque(userData)
                    .takeUnretainedValue()
                DispatchQueue.main.async {
                    manager.onAction?(action)
                }
                return noErr
            },
            1,
            &eventType,
            selfPointer,
            &eventHandler
        )
        if status != noErr {
            DiagnosticLog.error("InstallEventHandler failed with status \(status)")
        }
    }
}
