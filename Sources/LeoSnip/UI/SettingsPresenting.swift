import Foundation

/// The settings window, wherever it lives.
@MainActor
protocol SettingsPresenting: AnyObject {
    var delegate: SettingsDelegate? { get set }
    /// Opens the window or brings it forward.
    func show()
}
