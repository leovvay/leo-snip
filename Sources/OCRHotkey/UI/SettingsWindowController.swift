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

/// «Настройки…»: the shortcut field.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private weak var delegate: SettingsDelegate?
    private let recorder = ShortcutRecorderButton(frame: .zero)
    private let message = NSTextField(wrappingLabelWithString: "")

    init(delegate: SettingsDelegate) {
        self.delegate = delegate
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 150),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Настройки OCR Hotkey"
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
        let title = NSTextField(labelWithString: "Сочетание клавиш:")
        let reset = NSButton(title: "По умолчанию (\(HotkeyCombo.default.displayString))", target: self,
                             action: #selector(resetToDefault))
        let hint = NSTextField(wrappingLabelWithString:
            "Нажмите на поле и введите сочетание с ⌘, ⌃ или ⌥. ⇧⌘3, ⇧⌘4 и ⇧⌘5 оставлены системе.")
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
            recorder.widthAnchor.constraint(greaterThanOrEqualToConstant: 130),
            content.widthAnchor.constraint(equalToConstant: 440),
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
