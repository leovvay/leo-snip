import Foundation

/// User defaults of the app (domain local.leovvay.ocrhotkey). Reading never writes.
struct Preferences {
    enum Key {
        static let hotkeyKeyCode = "hotkeyKeyCode"      // Carbon virtual key code
        static let hotkeyModifiers = "hotkeyModifiers"  // Carbon modifier mask (cmdKey | shiftKey | controlKey | optionKey)
        static let joinLines = "joinLines"
        static let skipScreenRecordingCheck = "skipScreenRecordingCheck"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The stored shortcut, or the default when nothing valid is stored.
    var hotkey: HotkeyCombo {
        get {
            guard let code = defaults.object(forKey: Key.hotkeyKeyCode) as? Int,
                  let mods = defaults.object(forKey: Key.hotkeyModifiers) as? Int,
                  code >= 0, mods >= 0
            else { return .default }
            let combo = HotkeyCombo(keyCode: UInt32(code), modifiers: UInt32(mods))
            return combo.isAllowed ? combo : .default
        }
        nonmutating set {
            defaults.set(Int(newValue.keyCode), forKey: Key.hotkeyKeyCode)
            defaults.set(Int(newValue.modifiers), forKey: Key.hotkeyModifiers)
        }
    }

    var joinLines: Bool {
        get { defaults.bool(forKey: Key.joinLines) }
        nonmutating set { defaults.set(newValue, forKey: Key.joinLines) }
    }

    /// Escape hatch if the permission pre-check is wrong on some system: go straight to screencapture.
    var skipScreenRecordingCheck: Bool { defaults.bool(forKey: Key.skipScreenRecordingCheck) }
}
