import AppKit
import Carbon.HIToolbox

/// A global shortcut: Carbon virtual key code + Carbon modifier mask.
struct HotkeyCombo: Equatable, Codable {
    var keyCode: UInt32
    var modifiers: UInt32

    /// ⌃⇧⌘2
    static let `default` = HotkeyCombo(keyCode: UInt32(kVK_ANSI_2),
                                       modifiers: UInt32(controlKey | shiftKey | cmdKey))

    private static let knownModifiers = UInt32(cmdKey | shiftKey | controlKey | optionKey)

    /// ⇧⌘3, ⇧⌘4, ⇧⌘5 (also with ⌃ or ⌥): the system screenshot shortcuts. Never registered.
    var isSystemScreenshotShortcut: Bool {
        let keys: Set<UInt32> = [UInt32(kVK_ANSI_3), UInt32(kVK_ANSI_4), UInt32(kVK_ANSI_5)]
        let needed = UInt32(cmdKey | shiftKey)
        return keys.contains(keyCode) && (modifiers & needed) == needed
    }

    /// Needs ⌘, ⌃ or ⌥ (⇧ alone would swallow typing).
    var hasCommandModifier: Bool {
        modifiers & UInt32(cmdKey | controlKey | optionKey) != 0
    }

    /// May be registered: a known key, a real modifier, nothing unknown in the mask, not a system screenshot shortcut.
    var isAllowed: Bool {
        Self.keyLabels[keyCode] != nil && hasCommandModifier && (modifiers & ~Self.knownModifiers) == 0
            && !isSystemScreenshotShortcut
    }

    /// Why this cannot be the shortcut, as Settings words it; nil when it can.
    var rejection: String? {
        if isSystemScreenshotShortcut {
            return "⇧⌘3, ⇧⌘4 and ⇧⌘5 are system screenshot shortcuts and can't be used."
        }
        guard hasCommandModifier else { return "Add ⌘, ⌃ or ⌥." }
        guard isAllowed else { return "This key can't be used." }
        return nil
    }

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// From a key-down event (the Settings recorder).
    init(event: NSEvent) {
        var mods: UInt32 = 0
        let flags = event.modifierFlags
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        self.init(keyCode: UInt32(event.keyCode), modifiers: mods)
    }

    var cocoaModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        return flags
    }

    var keyLabel: String { Self.keyLabels[keyCode] ?? "?" }

    /// "⌃⇧⌘2"
    var displayString: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + keyLabel
    }

    /// Key equivalent for showing the shortcut in a menu item (empty when the key has no single character).
    var menuKeyEquivalent: String {
        let label = keyLabel
        return label.count == 1 ? label.lowercased() : ""
    }

    private static let keyLabels: [UInt32: String] = {
        let pairs: [(Int, String)] = [
            (kVK_ANSI_A, "A"), (kVK_ANSI_B, "B"), (kVK_ANSI_C, "C"), (kVK_ANSI_D, "D"), (kVK_ANSI_E, "E"),
            (kVK_ANSI_F, "F"), (kVK_ANSI_G, "G"), (kVK_ANSI_H, "H"), (kVK_ANSI_I, "I"), (kVK_ANSI_J, "J"),
            (kVK_ANSI_K, "K"), (kVK_ANSI_L, "L"), (kVK_ANSI_M, "M"), (kVK_ANSI_N, "N"), (kVK_ANSI_O, "O"),
            (kVK_ANSI_P, "P"), (kVK_ANSI_Q, "Q"), (kVK_ANSI_R, "R"), (kVK_ANSI_S, "S"), (kVK_ANSI_T, "T"),
            (kVK_ANSI_U, "U"), (kVK_ANSI_V, "V"), (kVK_ANSI_W, "W"), (kVK_ANSI_X, "X"), (kVK_ANSI_Y, "Y"),
            (kVK_ANSI_Z, "Z"),
            (kVK_ANSI_0, "0"), (kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"), (kVK_ANSI_4, "4"),
            (kVK_ANSI_5, "5"), (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"), (kVK_ANSI_8, "8"), (kVK_ANSI_9, "9"),
            (kVK_ANSI_Minus, "-"), (kVK_ANSI_Equal, "="), (kVK_ANSI_LeftBracket, "["), (kVK_ANSI_RightBracket, "]"),
            (kVK_ANSI_Semicolon, ";"), (kVK_ANSI_Quote, "'"), (kVK_ANSI_Comma, ","), (kVK_ANSI_Period, "."),
            (kVK_ANSI_Slash, "/"), (kVK_ANSI_Backslash, "\\"), (kVK_ANSI_Grave, "`"),
            (kVK_F1, "F1"), (kVK_F2, "F2"), (kVK_F3, "F3"), (kVK_F4, "F4"), (kVK_F5, "F5"), (kVK_F6, "F6"),
            (kVK_F7, "F7"), (kVK_F8, "F8"), (kVK_F9, "F9"), (kVK_F10, "F10"), (kVK_F11, "F11"), (kVK_F12, "F12"),
            (kVK_Space, "Space"), (kVK_Return, "↩"), (kVK_Tab, "⇥"),
            (kVK_LeftArrow, "←"), (kVK_RightArrow, "→"), (kVK_UpArrow, "↑"), (kVK_DownArrow, "↓"),
        ]
        return Dictionary(uniqueKeysWithValues: pairs.map { (UInt32($0.0), $0.1) })
    }()
}
