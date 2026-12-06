import AppKit

/// Wires the features together: shortcut -> region capture -> recognition -> pasteboard + HUD.
/// This is the resident part of the app, so it owns nothing heavy: no window ever (HUD and Settings belong to the
/// worker process), no status item while the icon is hidden, no engines between captures.
@MainActor
final class AppController: StatusMenuDelegate, SettingsDelegate {
    private let preferences: Preferences
    private let recognition: TextRecognitionService
    private let capturer: RegionCapturing
    private let hotkey: HotkeyRegistering
    private let hud: HUDPresenting
    private let output: TextOutput
    private let loginItem: LoginItemControlling
    private let settings: SettingsPresenting

    /// What the user has just asked for.
    enum Request {
        case capture
        case settings
    }

    /// How long an open region picker keeps the engines loaded. A picker left on screen longer gives them back;
    /// they start again when a region arrives.
    private static let pickerEngineHold: Double = 120

    private var menu: StatusMenuController?
    /// The icon was switched on or off. The agent runs with AppKit only while the icon is shown, and that is
    /// decided at launch: the agent has to start over.
    var onMenuBarIconChange: (() -> Void)?
    /// Asked before a request is served; true means the agent takes it from here (it starts the app over when the
    /// app was replaced on disk, and the new copy serves the request).
    var intercept: ((Request) -> Bool)?
    private var registeredHotkey: HotkeyCombo?
    private var lastText: String?
    private var isBusy = false

    init(recognition: TextRecognitionService,
         preferences: Preferences = Preferences(),
         capturer: RegionCapturing = ScreencaptureRegionCapture(),
         hotkey: HotkeyRegistering = CarbonHotkey(),
         hud: HUDPresenting,
         settings: SettingsPresenting,
         output: TextOutput,
         loginItem: LoginItemControlling = MainAppLoginItem()) {
        self.recognition = recognition
        self.preferences = preferences
        self.capturer = capturer
        self.hotkey = hotkey
        self.hud = hud
        self.settings = settings
        self.output = output
        self.loginItem = loginItem
        settings.delegate = self
    }

    var hidesMenuBarIcon: Bool { preferences.hideMenuBarIcon }

    /// `menuBar`: AppKit is running, so the status item can exist.
    func start(menuBar: Bool) {
        if menuBar, !preferences.hideMenuBarIcon { menu = StatusMenuController(delegate: self) }
        recognition.onStatusChange = { [weak self] _ in self?.menu?.refresh() }
        registerHotkey(preferences.hotkey)
        prepareOncePerBuild()
    }

    /// The engines normally start with a capture. The first start of a build (or after a system update) can be slow
    /// (venv creation, Vision compiling its model), so that one happens at launch instead of under the user's hands.
    private func prepareOncePerBuild() {
        let stamp = AppInfo.buildStamp
        guard preferences.preparedBuild != stamp else { return }
        Task {
            await recognition.prepare()
            if recognition.status == .ready { preferences.preparedBuild = stamp }
        }
    }

    /// Opening the app again (Finder, Spotlight, second launch) is the way back when the icon is hidden.
    func showSettings() {
        menuOpenSettings()
    }

    /// What the shortcut does.
    func captureRegion() {
        recognizeRegion()
    }

    func stop() async {
        hotkey.unregister()
        await recognition.shutdown()
    }

    /// Undoes `stop()`.
    func resume() {
        registerHotkey(preferences.hotkey)
    }

    // MARK: - Capture flow

    private func recognizeRegion() {
        guard !isBusy else { return }  // the picker or a recognition is already running
        if intercept?(.capture) == true { return }
        isBusy = true
        Task {
            await runCapture()
            isBusy = false
        }
    }

    private func runCapture() async {
        if !preferences.skipScreenRecordingCheck, !ScreenRecordingPermission.isGranted,
           !ScreenRecordingPermission.request() {
            Log.capture.notice("no Screen Recording permission")
            hud.show("Screen Recording access is required.\nAllow it in System Settings\nand restart Leo Snip.", duration: 5)
            return
        }

        // Only now, with a capture certain to start: the engines load while the user picks the region.
        let engines = EngineLease(recognition)
        defer { engines.end() }
        let abandoned = DispatchSource.makeTimerSource(queue: .main)
        abandoned.schedule(deadline: .now() + Self.pickerEngineHold)
        abandoned.setEventHandler { MainActor.assumeIsolated { engines.end() } }
        abandoned.resume()
        let outcome = await capturer.captureRegion()
        abandoned.cancel()

        let file: URL
        let captureMs: Double
        switch outcome {
        case .cancelled:
            return
        case .failed(let reason):
            Log.capture.error("capture failed: \(reason, privacy: .public)")
            hud.show("Couldn't capture the region", duration: 2.5)
            return
        case .captured(let url, let ms):
            file = url
            captureMs = ms
        }

        if !recognition.isReady {
            hud.show("Warming up models, please wait…", duration: nil)
        }
        let result = await recognition.recognize(imageAt: file)
        try? FileManager.default.removeItem(at: file)
        deliver(result, captureMs: captureMs)
    }

    private func deliver(_ result: RecognitionResult, captureMs: Double) {
        let t = result.timings
        let found = !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var copied = 0
        if found {
            // Kept for "Copy Last Result" only: without the menu nothing could ever read it back.
            if menu != nil { lastText = result.text }
            copied = copyToPasteboard(result.text)
        }
        // Timings and counts only, never the text.
        Log.capture.info("""
            capture_ms=\(captureMs, format: .fixed(precision: 1)) \
            vision_ms=\(t.vision ?? -1, format: .fixed(precision: 1)) \
            rapid_ms=\(t.rapid ?? -1, format: .fixed(precision: 1)) \
            merge_ms=\(t.merge ?? -1, format: .fixed(precision: 1)) \
            total_ms=\(t.total, format: .fixed(precision: 1)) \
            engine=\(result.engine.rawValue, privacy: .public) chars=\(copied)
            """)

        guard found else {
            hud.show("No text found", duration: 1.5)
            return
        }
        var message = "Copied: \(CharacterCount.characters(copied))"
        switch result.engine {
        case .hybrid, .none:
            hud.show(message, duration: 1.5)
        case .visionOnly:
            message += "\nRapidOCRLite unavailable — Vision only"
            hud.show(message, duration: 3)
        case .rapidOnly:
            message += "\nVision unavailable — RapidOCRLite only"
            hud.show(message, duration: 3)
        }
    }

    /// Returns the number of characters put on the pasteboard.
    private func copyToPasteboard(_ raw: String) -> Int {
        let text = preferences.joinLines ? LineJoiner.join(raw) : raw
        output.copy(text)
        return text.count
    }

    // MARK: - Shortcut

    @discardableResult
    private func registerHotkey(_ combo: HotkeyCombo) -> Bool {
        let ok = hotkey.register(combo) { [weak self] in self?.recognizeRegion() }
        registeredHotkey = ok ? combo : nil
        menu?.refresh()
        return ok
    }

    // MARK: - StatusMenuDelegate

    var menuStatus: RecognitionStatus { recognition.status }
    var menuHotkey: HotkeyCombo? { registeredHotkey }
    var menuHasLastResult: Bool { lastText != nil }
    var menuJoinLines: Bool { preferences.joinLines }
    var menuLaunchAtLogin: Bool { loginItem.isEnabled }

    func menuRecognizeRegion() {
        recognizeRegion()
    }

    func menuCopyLastResult() {
        guard let lastText else { return }
        let count = copyToPasteboard(lastText)
        hud.show("Copied: \(CharacterCount.characters(count))", duration: 1.5)
    }

    func menuToggleJoinLines() {
        preferences.joinLines.toggle()
        menu?.refresh()
    }

    func menuToggleLaunchAtLogin() {
        do {
            try loginItem.setEnabled(!loginItem.isEnabled)
        } catch {
            Log.app.error("login item change failed: \(error.localizedDescription, privacy: .public)")
            hud.show("Couldn't change launch at login", duration: 3)
        }
        menu?.refresh()
    }

    func menuOpenSettings() {
        if intercept?(.settings) == true { return }
        settings.show()
    }

    func menuQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - SettingsDelegate

    var settingsHotkey: HotkeyCombo { registeredHotkey ?? preferences.hotkey }

    func settingsApply(hotkey combo: HotkeyCombo) -> String? {
        if let reason = combo.rejection { return reason }
        guard registerHotkey(combo) else {
            registerHotkey(preferences.hotkey)
            return "The system refused to register this shortcut."
        }
        preferences.hotkey = combo
        return nil
    }

    var settingsHidesMenuBarIcon: Bool { preferences.hideMenuBarIcon }

    func settingsSetHidesMenuBarIcon(_ hidden: Bool) {
        guard hidden != preferences.hideMenuBarIcon else { return }
        preferences.hideMenuBarIcon = hidden
        onMenuBarIconChange?()
    }

    func settingsRecording(_ recording: Bool) {
        if recording {
            hotkey.unregister()  // so that pressing the current shortcut records it instead of capturing
        } else {
            registerHotkey(preferences.hotkey)
        }
    }
}

/// One `engage()` that is given back exactly once, by whoever gets there first: the end of the capture, or the
/// picker having been left open for too long.
@MainActor
private final class EngineLease {
    private let recognition: TextRecognitionService
    private var held = true

    init(_ recognition: TextRecognitionService) {
        self.recognition = recognition
        recognition.engage()
    }

    func end() {
        guard held else { return }
        held = false
        recognition.disengage()
    }
}
