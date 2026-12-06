import Foundation

/// What the menu's status line shows.
enum RecognitionStatus: Equatable, Codable {
    /// The engines are parked: nothing is loaded, the next capture starts them.
    case idle
    case starting
    /// Creating the helper's venv (first launch); the string is the current step, in Russian.
    case settingUp(String)
    case warming
    case ready
    /// RapidOCRLite is unavailable: captures give Vision-only text.
    case helperError(String)
}

/// How long start-up took, milliseconds.
struct StartupTimings {
    var venvInstall: Double?
    var helperReady: Double?
    var visionWarm: Double?
    var total: Double = 0
    var helper: HelperReadyInfo?
}

/// The whole recognition feature behind one interface: image file in, text out.
@MainActor
protocol TextRecognitionService: AnyObject {
    var status: RecognitionStatus { get }
    var onStatusChange: ((RecognitionStatus) -> Void)? { get set }
    var isReady: Bool { get }
    /// Starts the helper and warms both engines. Safe to call more than once.
    @discardableResult func prepare() async -> StartupTimings
    /// A capture is starting: bring the engines up now, without waiting, and keep them until `disengage()`.
    func engage()
    /// The capture is over (recognized or cancelled): the engines may be parked again.
    func disengage()
    /// Waits for `prepare`, then recognizes. Never throws: the result says which engines answered.
    func recognize(imageAt url: URL) async -> RecognitionResult
    func shutdown() async
}
