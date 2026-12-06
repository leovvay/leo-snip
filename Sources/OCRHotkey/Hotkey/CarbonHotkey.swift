import Carbon.HIToolbox
import Foundation

/// Global shortcut through Carbon `RegisterEventHotKey`: needs no Accessibility permission.
final class CarbonHotkey: HotkeyRegistering {
    private static let signature: OSType = 0x4F43_524B  // 'OCRK'

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var handler: (() -> Void)?

    deinit {
        unregister()
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    @discardableResult
    func register(_ combo: HotkeyCombo, handler: @escaping () -> Void) -> Bool {
        unregister()
        // The ban on ⇧⌘3/4/5 is enforced here too, whatever the caller read from defaults.
        guard combo.isAllowed else {
            Log.hotkey.error("refused shortcut key=\(combo.keyCode) mods=\(combo.modifiers)")
            return false
        }
        installEventHandler()
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            Log.hotkey.error("RegisterEventHotKey failed: \(status)")
            return false
        }
        hotKeyRef = ref
        self.handler = handler
        Log.hotkey.info("registered shortcut key=\(combo.keyCode) mods=\(combo.modifiers)")
        return true
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        handler = nil
    }

    private func installEventHandler() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == CarbonHotkey.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let me = Unmanaged<CarbonHotkey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { me.handler?() }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &spec,
                            Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
    }
}
