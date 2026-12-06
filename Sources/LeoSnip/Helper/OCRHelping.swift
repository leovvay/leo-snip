import Foundation

/// What the helper says when its engine is loaded and warm.
struct HelperReadyInfo {
    var importMs: Double
    var initMs: Double
    var warmMs: Double?
    var python: String
}

/// Answer to a "merge" request.
struct HelperMergeResult {
    var text: String
    var rapidOK: Bool
    var rapidError: String?
    var visionOK: Bool
    /// "begin" sent -> RapidOCRLite answer line received, milliseconds.
    var rapidRoundTripMs: Double?
    /// Helper's own RapidOCRLite time (decode + engine + assemble).
    var rapidEngineMs: Double?
    /// "merge" sent -> result line received.
    var mergeRoundTripMs: Double
    /// hybrid_B.merge() alone.
    var mergeFunctionMs: Double?
}

enum HelperError: Error, CustomStringConvertible {
    case notRunning
    case died
    case timeout
    case fatal(String)
    case badAnswer(String)

    var description: String {
        switch self {
        case .notRunning: return "helper is not running"
        case .died: return "helper exited"
        case .timeout: return "helper did not answer in time"
        case .fatal(let m): return m
        case .badAnswer(let m): return "unexpected helper answer: \(m)"
        }
    }
}

/// The resident RapidOCRLite + hybrid-B process. One request at a time:
/// `begin` starts RapidOCRLite on an image, `finish` hands over the Vision record and returns the merged text.
protocol OCRHelping: AnyObject {
    var isRunning: Bool { get }
    var processIdentifier: Int32? { get }
    func start() async throws -> HelperReadyInfo
    func begin(id: Int, imagePath: String) throws
    func finish(id: Int, visionRecordJSON: String?, dumpRapidTo: String?) async throws -> HelperMergeResult
    func stop()
}
