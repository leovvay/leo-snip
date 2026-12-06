import AppKit

/// Wires the features together: shortcut -> region capture -> recognition -> pasteboard + HUD.
@MainActor
final class AppController: StatusMenuDelegate, SettingsDelegate {
    private let preferences: Preferences
    private let recognition: TextRecognitionService
    private let capturer: RegionCapturing
    private let hotkey: HotkeyRegistering
    private let hud: HUDPresenting
    private let output: TextOutput
    private let loginItem: LoginItemControlling

    private var menu: StatusMenuController?
    private var settings: SettingsWindowController?
    private var registeredHotkey: HotkeyCombo?
    private var lastText: String?
    private var isBusy = false

    init(recognition: TextRecognitionService,
         preferences: Preferences = Preferences(),
         capturer: RegionCapturing = ScreencaptureRegionCapture(),
         hotkey: HotkeyRegistering = CarbonHotkey(),
         hud: HUDPresenting? = nil,
         output: TextOutput = GeneralPasteboardOutput(),
         loginItem: LoginItemControlling = MainAppLoginItem()) {
        self.recognition = recognition
        self.preferences = preferences
        self.capturer = capturer
        self.hotkey = hotkey
        self.hud = hud ?? HUDPanel()
        self.output = output
        self.loginItem = loginItem
    }

    func start() {
        menu = StatusMenuController(delegate: self)
        recognition.onStatusChange = { [weak self] _ in self?.menu?.refresh() }
        registerHotkey(preferences.hotkey)
        Task { await recognition.prepare() }
    }

    func stop() async {
        hotkey.unregister()
        await recognition.shutdown()
    }

    // MARK: - Capture flow

    private func recognizeRegion() {
        guard !isBusy else { return }  // the picker or a recognition is already running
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
            hud.show("Нужен доступ к записи экрана.\nРазрешите его в Системных настройках\nи перезапустите OCR Hotkey.", duration: 5)
            return
        }

        let file: URL
        let captureMs: Double
        switch await capturer.captureRegion() {
        case .cancelled:
            return
        case .failed(let reason):
            Log.capture.error("capture failed: \(reason, privacy: .public)")
            hud.show("Не удалось сделать снимок области", duration: 2.5)
            return
        case .captured(let url, let ms):
            file = url
            captureMs = ms
        }

        if !recognition.isReady {
            hud.show("Прогрев моделей, подождите…", duration: nil)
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
            lastText = result.text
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
            hud.show("Текст не найден", duration: 1.5)
            return
        }
        var message = "Скопировано: \(RussianPlural.characters(copied))"
        switch result.engine {
        case .hybrid, .none:
            hud.show(message, duration: 1.5)
        case .visionOnly:
            message += "\nRapidOCRLite недоступен — только Vision"
            hud.show(message, duration: 3)
        case .rapidOnly:
            message += "\nVision недоступен — только RapidOCRLite"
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
        hud.show("Скопировано: \(RussianPlural.characters(count))", duration: 1.5)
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
            hud.show("Не удалось изменить запуск при входе", duration: 3)
        }
        menu?.refresh()
    }

    func menuOpenSettings() {
        if settings == nil { settings = SettingsWindowController(delegate: self) }
        settings?.show()
    }

    func menuQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - SettingsDelegate

    var settingsHotkey: HotkeyCombo { registeredHotkey ?? preferences.hotkey }

    func settingsApply(hotkey combo: HotkeyCombo) -> String? {
        if combo.isSystemScreenshotShortcut {
            return "⇧⌘3, ⇧⌘4 и ⇧⌘5 — системные снимки экрана, их занимать нельзя."
        }
        guard combo.hasCommandModifier else { return "Добавьте ⌘, ⌃ или ⌥." }
        guard combo.isAllowed else { return "Эту клавишу использовать нельзя." }
        guard registerHotkey(combo) else {
            registerHotkey(preferences.hotkey)
            return "Система не дала зарегистрировать это сочетание."
        }
        preferences.hotkey = combo
        return nil
    }

    func settingsRecording(_ recording: Bool) {
        if recording {
            hotkey.unregister()  // so that pressing the current shortcut records it instead of capturing
        } else {
            registerHotkey(preferences.hotkey)
        }
    }
}
