import Foundation

enum CaptureOutcome {
    /// A PNG at native (Retina) pixels. The caller deletes it.
    case captured(file: URL, milliseconds: Double)
    /// The user pressed Escape: nothing was written.
    case cancelled
    case failed(String)
}

/// Lets the user pick a screen region and returns it as an image file.
protocol RegionCapturing {
    func captureRegion() async -> CaptureOutcome
}
