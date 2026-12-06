import Foundation

/// Which engines produced the text.
enum RecognitionEngine: String, Codable {
    case hybrid = "hybrid"            // RapidOCRLite + Vision merged by hybrid-B
    case visionOnly = "vision-only"   // RapidOCRLite unavailable
    case rapidOnly = "rapid-only"     // Vision failed; hybrid-B returns the cleaned RapidOCRLite text
    case none = "none"                // both failed
}

/// Milliseconds, measured in the app from "image file is ready".
struct RecognitionTimings: Codable {
    var total: Double = 0
    /// Image decode + Vision call + line reconstruction.
    var vision: Double?
    /// Vision call alone.
    var visionOCR: Double?
    /// "begin" sent -> RapidOCRLite answer received.
    var rapid: Double?
    /// The helper's own number: decode + engine + assemble.
    var rapidEngine: Double?
    /// "merge" sent -> merged text received.
    var merge: Double?
    /// hybrid_B.merge() alone.
    var mergeFunction: Double?
}

struct RecognitionResult: Codable {
    var text: String
    var engine: RecognitionEngine
    var timings: RecognitionTimings
    /// Why the result is not a full hybrid, if it is not (for the log and the CLI, never shown with the text).
    var note: String?
}
