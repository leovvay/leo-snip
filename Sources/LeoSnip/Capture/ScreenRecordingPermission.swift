import AppKit
import CoreGraphics

/// Screen Recording (TCC) for this app; `screencapture` runs on the app's behalf.
/// Nothing here is called at launch: the system prompt appears on the first capture, not before.
enum ScreenRecordingPermission {
    static var isGranted: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt the first time; later calls only report the current state.
    static func request() -> Bool { CGRequestScreenCaptureAccess() }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
