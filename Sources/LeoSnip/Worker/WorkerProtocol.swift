import Foundation

/// The agent (resident, holds the shortcut) and the worker (short-lived, holds the engines and the HUD) talk in
/// JSON Lines over the worker's stdin/stdout. The worker exits when its stdin closes.

/// Agent -> worker.
enum WorkerRequest: Codable {
    /// Start the helper and warm both engines now.
    case prewarm
    /// Recognize the image file; answered by `WorkerEvent.result` with the same id.
    case recognize(id: Int, path: String)
    /// `duration` nil keeps the message until the next `showHUD` or `hideHUD`.
    case showHUD(message: String, duration: Double?)
    case hideHUD
    /// Put the text on the general pasteboard.
    case copy(text: String)
    /// Open the settings window (or bring it forward) showing this state.
    case showSettings(SettingsState)
    /// Answer to `SettingsEvent.applyHotkey`: the shortcut now in force and, when the new one was refused, why.
    case hotkeyApplied(error: String?, current: HotkeyCombo)
}

/// What the settings window shows; the agent owns the values.
struct SettingsState: Codable {
    var hotkey: HotkeyCombo
    var hidesMenuBarIcon: Bool
}

/// What the user did in the settings window.
enum SettingsEvent: Codable {
    /// The shortcut recorder is listening: the global shortcut must not fire.
    case recording(Bool)
    case applyHotkey(HotkeyCombo)
    case hideIcon(Bool)
    case closed
}

/// Worker -> agent.
enum WorkerEvent: Codable {
    case status(RecognitionStatus)
    case result(id: Int, result: RecognitionResult)
    case settings(SettingsEvent)
    /// The system delivered "open the app again" to the worker instead of the agent.
    case reopen
    /// The system asked the worker to quit: the whole app should.
    case quit
}

/// One message per line.
enum WorkerLine {
    static func encode<T: Encodable>(_ message: T) -> Data? {
        guard var data = try? JSONEncoder().encode(message) else { return nil }
        data.append(0x0A)
        return data
    }

    static func decode<T: Decodable>(_ type: T.Type, from line: Data) -> T? {
        try? JSONDecoder().decode(type, from: line)
    }
}

/// Splits a byte stream into lines.
struct LineSplitter {
    private var pending = Data()

    /// Feeds a chunk and returns the complete lines it finished (without the newline).
    mutating func feed(_ chunk: Data) -> [Data] {
        pending.append(chunk)
        var lines: [Data] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            let line = pending.subdata(in: pending.startIndex..<nl)
            pending.removeSubrange(pending.startIndex...nl)
            if !line.isEmpty { lines.append(line) }
        }
        return lines
    }
}
