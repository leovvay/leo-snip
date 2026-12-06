import AppKit

/// Click, then press a shortcut. Escape cancels.
@MainActor
final class ShortcutRecorderButton: NSButton {
    /// A valid-looking key press while recording. Return an error text (Russian) to reject it.
    var onRecord: ((HotkeyCombo) -> String?)?
    /// Recording started or ended (the app suspends its global shortcut meanwhile).
    var onRecordingChange: ((Bool) -> Void)?
    var onMessage: ((String) -> Void)?

    var combo: HotkeyCombo? {
        didSet { updateTitle() }
    }

    private(set) var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            updateTitle()
            onRecordingChange?(isRecording)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(toggleRecording)
        updateTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        return super.resignFirstResponder()
    }

    @objc private func toggleRecording() {
        if isRecording {
            isRecording = false
        } else {
            window?.makeFirstResponder(self)
            isRecording = true
            onMessage?("Нажмите сочетание клавиш. Esc — отмена.")
        }
    }

    // ⌘-combinations arrive here, the rest in keyDown.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        handle(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        handle(event)
    }

    private func handle(_ event: NSEvent) {
        let candidate = HotkeyCombo(event: event)
        if event.keyCode == 53, candidate.modifiers == 0 {  // Escape
            isRecording = false
            onMessage?("")
            return
        }
        if let error = onRecord?(candidate) {
            onMessage?(error)
            return
        }
        combo = candidate
        isRecording = false
    }

    private func updateTitle() {
        title = isRecording ? "Нажмите сочетание…" : (combo?.displayString ?? "—")
    }
}
