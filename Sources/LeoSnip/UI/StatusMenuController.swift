import AppKit

/// What the menu needs from the app.
@MainActor
protocol StatusMenuDelegate: AnyObject {
    var menuStatus: RecognitionStatus { get }
    var menuHotkey: HotkeyCombo? { get }
    var menuHasLastResult: Bool { get }
    var menuJoinLines: Bool { get }
    var menuLaunchAtLogin: Bool { get }
    func menuRecognizeRegion()
    func menuCopyLastResult()
    func menuToggleJoinLines()
    func menuToggleLaunchAtLogin()
    func menuOpenSettings()
    func menuQuit()
}

/// The menu-bar item and its menu. Exists only in an agent that was launched with the icon shown.
@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private weak var delegate: StatusMenuDelegate?

    private let recognizeItem = NSMenuItem(title: "Recognize Region", action: #selector(recognize), keyEquivalent: "")
    private let copyLastItem = NSMenuItem(title: "Copy Last Result", action: #selector(copyLast), keyEquivalent: "")
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let joinLinesItem = NSMenuItem(title: "Join Lines", action: #selector(toggleJoinLines), keyEquivalent: "")
    private let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let quitItem = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "")

    init(delegate: StatusMenuDelegate) {
        self.delegate = delegate
        super.init()

        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: AppInfo.name)
            image?.isTemplate = true
            button.image = image
            if image == nil { button.title = "Snip" }
            button.toolTip = AppInfo.name
        }

        menu.autoenablesItems = false
        menu.delegate = self
        statusLine.isEnabled = false
        let items = [recognizeItem, copyLastItem, .separator(), statusLine, .separator(), joinLinesItem, settingsItem,
                     loginItem, .separator(), quitItem]
        for item in items {
            if item.action != nil { item.target = self }
            menu.addItem(item)
        }
        statusItem.menu = menu
        statusItem.isVisible = true  // the system remembers an item that was once hidden
        refresh()
    }

    /// Re-reads everything from the delegate (also called when the status changes while the menu is open).
    func refresh() {
        guard let delegate else { return }
        if let combo = delegate.menuHotkey {
            recognizeItem.keyEquivalent = combo.menuKeyEquivalent
            recognizeItem.keyEquivalentModifierMask = combo.cocoaModifiers
        } else {
            recognizeItem.keyEquivalent = ""
        }
        copyLastItem.isEnabled = delegate.menuHasLastResult
        statusLine.title = Self.title(for: delegate.menuStatus)
        joinLinesItem.state = delegate.menuJoinLines ? .on : .off
        loginItem.state = delegate.menuLaunchAtLogin ? .on : .off
    }

    static func title(for status: RecognitionStatus) -> String {
        switch status {
        case .idle: return "Ready — engines start with a capture"
        case .starting, .warming: return "Warming up…"
        case .settingUp(let step): return "Setting up environment: \(step)…"
        case .ready: return "Ready"
        case .helperError: return "Helper error — Vision only"
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
    }

    @objc private func recognize() { delegate?.menuRecognizeRegion() }
    @objc private func copyLast() { delegate?.menuCopyLastResult() }
    @objc private func toggleJoinLines() { delegate?.menuToggleJoinLines() }
    @objc private func toggleLogin() { delegate?.menuToggleLaunchAtLogin() }
    @objc private func openSettings() { delegate?.menuOpenSettings() }
    @objc private func quit() { delegate?.menuQuit() }
}
