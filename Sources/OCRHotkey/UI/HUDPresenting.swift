import Foundation

/// Small transient message near the cursor.
@MainActor
protocol HUDPresenting: AnyObject {
    /// `duration` nil keeps the message until the next `show` or `hide`.
    func show(_ message: String, duration: TimeInterval?)
    func hide()
}
