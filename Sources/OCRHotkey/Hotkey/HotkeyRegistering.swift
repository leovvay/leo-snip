import Foundation

/// One global shortcut at a time.
protocol HotkeyRegistering: AnyObject {
    /// Replaces the current registration. Returns false (and registers nothing) when the combo is not allowed
    /// or the system refuses it.
    @discardableResult
    func register(_ combo: HotkeyCombo, handler: @escaping () -> Void) -> Bool
    func unregister()
}
