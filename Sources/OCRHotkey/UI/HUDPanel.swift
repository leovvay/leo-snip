import AppKit

/// Borderless non-activating panel: never takes focus, ignores the mouse, floats over full-screen apps.
@MainActor
final class HUDPanel: HUDPresenting {
    private static let maxTextWidth: CGFloat = 420
    private static let padding = NSSize(width: 14, height: 9)

    private var panel: NSPanel?
    private var label: NSTextField?
    private var hideWork: DispatchWorkItem?
    private var generation = 0

    func show(_ message: String, duration: TimeInterval?) {
        let panel = self.panel ?? makePanel()
        guard let label else { return }
        hideWork?.cancel()
        hideWork = nil
        generation += 1

        label.stringValue = message
        let textSize = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: Self.maxTextWidth, height: 400))
            ?? NSSize(width: 200, height: 18)
        let size = NSSize(width: ceil(textSize.width) + 2 * Self.padding.width,
                          height: ceil(textSize.height) + 2 * Self.padding.height)
        label.frame = NSRect(x: Self.padding.width, y: Self.padding.height,
                             width: ceil(textSize.width), height: ceil(textSize.height))
        panel.setFrame(NSRect(origin: origin(for: size), size: size), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        if let duration {
            let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        generation += 1
        panel?.orderOut(nil)
    }

    private func fadeOut() {
        guard let panel else { return }
        let shown = generation
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == shown else { return }  // a newer message is up
                self.panel?.orderOut(nil)
            }
        })
    }

    /// Below and to the right of the cursor, kept inside the screen the cursor is on.
    private func origin(for size: NSSize) -> NSPoint {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        var origin = NSPoint(x: mouse.x + 16, y: mouse.y - 20 - size.height)
        if let visible = screen?.visibleFrame {
            if origin.x + size.width > visible.maxX - 8 { origin.x = mouse.x - 16 - size.width }
            if origin.y < visible.minY + 8 { origin.y = mouse.y + 20 }
            origin.x = min(max(origin.x, visible.minX + 8), visible.maxX - size.width - 8)
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
        }
        return origin
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 36),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 9
        background.layer?.masksToBounds = true
        background.autoresizingMask = [.width, .height]
        panel.contentView = background

        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.isSelectable = false
        label.maximumNumberOfLines = 4
        background.addSubview(label)

        self.label = label
        self.panel = panel
        return panel
    }
}
