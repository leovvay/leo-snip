import Foundation

/// The settings window as the agent sees it: the window belongs to the worker, the values stay with the agent's
/// `SettingsDelegate`.
@MainActor
final class WorkerSettings: SettingsPresenting {
    weak var delegate: SettingsDelegate?
    private let worker: WorkerClient
    private var isOpen = false
    private var isRecording = false

    init(worker: WorkerClient) {
        self.worker = worker
        worker.observe(event: { [weak self] event in
            if case .settings(let action) = event { self?.handle(action) }
        }, exit: { [weak self] in
            self?.windowGone()
        })
    }

    func show() {
        guard let delegate else { return }
        let state = SettingsState(hotkey: delegate.settingsHotkey, hidesMenuBarIcon: delegate.settingsHidesMenuBarIcon)
        guard worker.send(.showSettings(state)) else { return }
        if !isOpen {
            isOpen = true
            worker.hold()  // the worker stays for as long as the window is open
        }
    }

    private func handle(_ action: SettingsEvent) {
        guard let delegate else { return }
        switch action {
        case .recording(let recording):
            isRecording = recording
            delegate.settingsRecording(recording)
        case .applyHotkey(let combo):
            let error = delegate.settingsApply(hotkey: combo)
            worker.send(.hotkeyApplied(error: error, current: delegate.settingsHotkey))
        case .hideIcon(let hidden):
            delegate.settingsSetHidesMenuBarIcon(hidden)
        case .closed:
            windowGone()
        }
    }

    /// Closed by the user, or the worker went away with it.
    private func windowGone() {
        if isRecording {
            isRecording = false
            delegate?.settingsRecording(false)  // puts the global shortcut back
        }
        if isOpen {
            isOpen = false
            worker.release()
        }
    }
}
