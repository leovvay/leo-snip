import AppKit

/// The worker process (`LeoSnip --worker`): owns both engines and every window (HUD, Settings) while the agent keeps
/// its stdin open.
/// Everything heavy lives here, so that the resident agent stays a shortcut listener and nothing else.
@MainActor
final class WorkerHost: NSObject, NSApplicationDelegate {
    private let service: HybridRecognitionService
    private let hud = HUDPanel()
    private let output: FileHandle
    private let clock = ContinuousClock()
    /// When the HUD message on screen ends; nil when nothing timed is showing.
    private var hudEnds: ContinuousClock.Instant?
    private var closing = false
    private var settings: SettingsWindowController?
    private var settingsState = SettingsState(hotkey: .default, hidesMenuBarIcon: false)

    /// Never returns: runs the worker until the agent closes the pipe.
    /// `prewarm`: the worker was started for a capture, so the engines start loading before anything else does.
    static func main(prewarm: Bool) -> Never {
        // Events go through a private copy of stdout; fd 1 itself points at stderr, so nothing else can write there.
        let events = FileHandle(fileDescriptor: dup(STDOUT_FILENO), closeOnDealloc: false)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        guard let resources = BundledResources.locate() else { exit(3) }

        let host = WorkerHost(resources: resources, output: events)
        if prewarm {
            // One turn of the run loop gets the helper process and the Vision warm-up going on their own threads;
            // AppKit (needed only for the HUD) comes up meanwhile.
            host.handle(.prewarm)
            CFRunLoopRunInMode(.defaultMode, 0, false)
        }
        host.startReading()
        let app = NSApplication.shared
        app.delegate = host
        app.setActivationPolicy(.accessory)
        app.run()
        exit(0)
    }

    private init(resources: BundledResources, output: FileHandle) {
        self.service = HybridRecognitionService(resources: resources)
        self.output = output
        super.init()
        service.onStatusChange = { [weak self] status in self?.emit(.status(status)) }
    }

    // MARK: - Requests

    private func startReading() {
        let input = FileHandle.standardInput
        let thread = Thread { [weak self] in
            var splitter = LineSplitter()
            while true {
                let chunk = input.availableData
                if chunk.isEmpty { break }  // EOF: the agent let go of us, or died
                for line in splitter.feed(chunk) {
                    guard let request = WorkerLine.decode(WorkerRequest.self, from: line) else { continue }
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(request) } }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.inputClosed() } }
        }
        thread.name = "worker-requests"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func handle(_ request: WorkerRequest) {
        switch request {
        case .prewarm:
            Task { await service.prepare() }
        case .recognize(let id, let path):
            Task {
                let result = await service.recognize(imageAt: URL(fileURLWithPath: path))
                emit(.result(id: id, result: result))
            }
        case .showHUD(let message, let duration):
            hud.show(message, duration: duration)
            hudEnds = duration.map { clock.now + .seconds($0 + 0.3) }  // + the fade
        case .hideHUD:
            hud.hide()
            hudEnds = nil
        case .copy(let text):
            GeneralPasteboardOutput().copy(text)
        case .showSettings(let state):
            settingsState = state
            showSettings()
        case .hotkeyApplied(let error, let current):
            settingsState.hotkey = current
            settings?.hotkeyApplied(current, error: error)
        }
    }

    private func showSettings() {
        if settings == nil {
            let controller = SettingsWindowController(delegate: self)
            controller.onClose = { [weak self] in
                self?.emit(.settings(.closed))
                // Not from inside the window's own callback.
                DispatchQueue.main.async { self?.settings = nil }
            }
            settings = controller
        }
        settings?.show()
    }

    private func emit(_ event: WorkerEvent) {
        guard let line = WorkerLine.encode(event) else { return }
        try? output.write(contentsOf: line)  // a dead agent is noticed on stdin, not here
    }

    /// The agent is done with us: stop the helper, let a message that is still on screen finish, leave.
    private func inputClosed() {
        guard !closing else { return }
        closing = true
        Task {
            await service.shutdown()
            if let ends = hudEnds, ends > clock.now {
                try? await Task.sleep(until: ends, clock: clock)
            }
            exit(0)
        }
    }

    // MARK: - NSApplicationDelegate

    /// The system may address "open again" and "quit" to this process instead of the agent: pass them on.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        emit(.reopen)
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        emit(.quit)
        return .terminateNow
    }
}

/// The window's values belong to the agent: changes are sent there, and the agent's answer corrects the window.
extension WorkerHost: SettingsDelegate {
    var settingsHotkey: HotkeyCombo { settingsState.hotkey }

    func settingsApply(hotkey combo: HotkeyCombo) -> String? {
        if let reason = combo.rejection { return reason }
        emit(.settings(.applyHotkey(combo)))  // registered by the agent; `hotkeyApplied` reports how it went
        return nil
    }

    func settingsRecording(_ recording: Bool) {
        emit(.settings(.recording(recording)))
    }

    var settingsHidesMenuBarIcon: Bool { settingsState.hidesMenuBarIcon }

    func settingsSetHidesMenuBarIcon(_ hidden: Bool) {
        settingsState.hidesMenuBarIcon = hidden
        emit(.settings(.hideIcon(hidden)))
    }
}
