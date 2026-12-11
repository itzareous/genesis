import Carbon.HIToolbox

/// A system-wide hotkey (default ⌥Space). Carbon hotkeys need no Accessibility permission.
final class Hotkey {
    nonisolated(unsafe) private static var handlers: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var installed = false
    private var ref: EventHotKeyRef?

    @discardableResult
    init?(keyCode: Int = kVK_Space, modifiers: Int = optionKey, id: UInt32 = 1, handler: @escaping () -> Void) {
        if !Hotkey.installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                Hotkey.handlers[hk.id]?()
                return noErr
            }, 1, &spec, nil, nil)
            Hotkey.installed = true
        }
        Hotkey.handlers[id] = handler
        let hkID = EventHotKeyID(signature: OSType(0x47454E53), id: id) // 'GENS'
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hkID, GetApplicationEventTarget(), 0, &ref)
        if status != noErr { return nil }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
    }
}
