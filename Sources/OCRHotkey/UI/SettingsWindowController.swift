import AppKit

/// What the Settings window needs from the app.
@MainActor
protocol SettingsDelegate: AnyObject {
    var settingsHotkey: HotkeyCombo { get }
    /// Applies a new shortcut. Returns an error text (Russian) when it cannot be used.
    func settingsApply(hotkey: HotkeyCombo) -> String?
    /// The recorder is listening: the global shortcut must not fire.
    func settingsRecording(_ recording: Bool)
}

/// "Settings…": the shortcut field.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private weak var delegate: SettingsDelegate?
    private let recorder = ShortcutRecorderButton(frame: .zero)
    private let message = NSTextField(wrappingLabelWithString: "")

    init(delegate: SettingsDelegate) {
        self.delegate = delegate
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 150),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "OCR Hotkey Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent(in: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    func show() {
        recorder.combo = delegate?.settingsHotkey
        message.stringValue = ""
        guard let window else { return }
        if !window.isVisible { window.center() }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)  // ends a recording in progress
    }

    private func buildContent(in window: NSWindow) {
        let title = NSTextField(labelWithString: "Keyboard shortcut:")
        let reset = NSButton(title: "Default", target: self, action: #selector(resetToDefault))
        reset.toolTip = HotkeyCombo.default.displayString
        let hint = NSTextField(wrappingLabelWithString:
            "Click the field and press a shortcut that includes ⌘, ⌃ or ⌥. ⇧⌘3, ⇧⌘4 and ⇧⌘5 are reserved by the system.")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        message.textColor = .systemRed
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        recorder.onRecord = { [weak self] combo in
            guard let self else { return nil }
            if let error = self.delegate?.settingsApply(hotkey: combo) { return error }
            self.message.stringValue = ""
            return nil
        }
        recorder.onRecordingChange = { [weak self] recording in
            self?.delegate?.settingsRecording(recording)
        }
        recorder.onMessage = { [weak self] text in
            self?.message.stringValue = text
        }

        let row = NSStackView(views: [title, recorder, reset])
        row.orientation = .horizontal
        row.spacing = 10
        let column = NSStackView(views: [row, hint, message])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 10
        column.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        column.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            column.topAnchor.constraint(equalTo: content.topAnchor),
            column.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            recorder.widthAnchor.constraint(equalToConstant: 150),
            content.widthAnchor.constraint(equalToConstant: 460),
        ])
        window.contentView = content
    }

    @objc private func resetToDefault() {
        window?.makeFirstResponder(nil)
        if let error = delegate?.settingsApply(hotkey: .default) {
            message.stringValue = error
        } else {
            recorder.combo = .default
            message.stringValue = ""
        }
    }
}
