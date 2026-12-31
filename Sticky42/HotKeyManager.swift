import AppKit
import Carbon

/// Registers the two global shortcuts with Carbon's
/// RegisterEventHotKey. That API is sandbox-safe and needs no
/// Accessibility or Input Monitoring permission.
///
/// Registration is exclusive: if another app already holds a
/// combination exclusively, registration fails visibly instead of
/// succeeding silently while never delivering an event (the
/// Build 1 behaviour, where the shortcuts simply did nothing).
final class HotKeyManager {
    enum Action: UInt32 {
        case newSticky = 1
        case fromClipboard = 2
    }

    var onAction: ((Action) -> Void)?

    private var hotKeyRefs: [Action: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?
    /// The last requested pair, so a pause (while a new shortcut is
    /// being recorded) can be resumed without the caller restating
    /// it. Either side can be nil when that shortcut must not be
    /// registered at all (a reserved menu combination).
    private var current: (newSticky: Shortcut?, fromClipboard: Shortcut?)?
    private(set) var isPaused = false

    /// Registers both shortcuts, replacing any previous registration.
    /// A nil shortcut is skipped entirely (reserved menu
    /// combination). Returns the actions that could not be
    /// registered, for example because another app already owns the
    /// combination.
    @discardableResult
    func register(newSticky: Shortcut?, fromClipboard: Shortcut?) -> [Action] {
        installEventHandlerIfNeeded()
        unregisterAll()
        current = (newSticky, fromClipboard)
        isPaused = false
        var failed: [Action] = []
        if let newSticky = newSticky,
           !register(shortcut: newSticky, action: .newSticky) {
            failed.append(.newSticky)
        }
        if let fromClipboard = fromClipboard,
           !register(shortcut: fromClipboard, action: .fromClipboard) {
            failed.append(.fromClipboard)
        }
        return failed
    }

    /// Temporarily unregisters both shortcuts, for example while the
    /// user records a new combination and the recorder must receive
    /// the key press instead of the global shortcut firing.
    func pause() {
        guard !isPaused else { return }
        isPaused = true
        unregisterAll()
    }

    /// Re-registers the pair from before the pause. Returns the
    /// actions that could not be registered, like `register`.
    @discardableResult
    func resume() -> [Action] {
        guard isPaused, let current = current else { return [] }
        return register(
            newSticky: current.newSticky,
            fromClipboard: current.fromClipboard
        )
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
            OptionBits(kEventHotKeyExclusive),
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

/// Translates a virtual key code to the character it produces in
/// the current keyboard layout, so shortcut checks and labels follow
/// the user's layout (German QWERTZ swaps the Z and Y positions
/// compared to ANSI) instead of a fixed US table.
enum KeyboardLayout {
    /// Posted (distributed) when the user switches keyboard layout.
    static let selectedInputSourceChangedNotification = Notification.Name(
        kTISNotifySelectedKeyboardInputSourceChanged as String
    )

    static func character(forKeyCode keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?
            .takeRetainedValue(),
            let layoutPointer = TISGetInputSourceProperty(
                source,
                kTISPropertyUnicodeKeyLayoutData
            )
        else {
            return nil
        }
        let layoutData = Unmanaged<CFData>
            .fromOpaque(layoutPointer)
            .takeUnretainedValue() as Data
        return layoutData.withUnsafeBytes {
            (rawBuffer: UnsafeRawBufferPointer) -> String? in
            guard let baseAddress = rawBuffer.baseAddress else {
                return nil
            }
            let layout = baseAddress
                .assumingMemoryBound(to: UCKeyboardLayout.self)
            var deadKeyState: UInt32 = 0
            var characters = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(
                layout,
                UInt16(keyCode),
                UInt16(kUCKeyActionDown),
                0,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                characters.count,
                &length,
                &characters
            )
            guard status == noErr, length > 0 else {
                return nil
            }
            return String(utf16CodeUnits: characters, count: length)
        }
    }
}
