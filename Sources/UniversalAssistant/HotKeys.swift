import Carbon
import Foundation

/// Global hotkeys via Carbon RegisterEventHotKey: works without Accessibility permission.
enum HotKeys {
    static let toggle: (key: UInt32, mods: UInt32, label: String) = (49, UInt32(optionKey), "⌥ Space")      // Space
    static let stop: (key: UInt32, mods: UInt32, label: String) = (53, UInt32(optionKey), "⌥ Esc")          // Escape

    private static var handlers: [UInt32: () -> Void] = [:]
    private static var refs: [EventHotKeyRef?] = []
    private static var installed = false

    static func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, _ handler: @escaping () -> Void) {
        installOnce()
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x5541_4153), id: id)   // 'UAAS'
        RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
        handlers[id] = handler
    }

    private static func installOnce() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            DispatchQueue.main.async { HotKeys.handlers[hk.id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}
