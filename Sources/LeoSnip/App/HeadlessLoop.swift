import Carbon.HIToolbox
import Foundation

/// The agent's event loop while the menu-bar icon is hidden: Carbon events (the shortcut) and Apple events
/// ("open again", "quit") and nothing else. Without AppKit the resident process is less than half the size.
@MainActor
enum HeadlessLoop {
    /// The Apple event manager does not keep its handlers alive.
    private static var appleEvents: AppleEvents?

    /// Runs the agent for the life of the process.
    static func run(_ agent: Agent) -> Never {
        let appleEvents = AppleEvents(reopen: { agent.reopen() }, quit: { quit(agent) })
        appleEvents.install()
        self.appleEvents = appleEvents
        agent.onQuitRequested = { quit(agent) }
        agent.controller.start(menuBar: false)
        Log.app.info("launched (no menu-bar icon)")

        while true {
            var next: EventRef?
            let status = ReceiveNextEvent(0, nil, -1 /* kEventDurationForever */, true, &next)
            guard status == noErr, let event = next else {
                // Not expected. Leaving is better than spinning: the shortcut would be dead either way.
                Log.app.fault("event loop failed: \(status)")
                exit(1)
            }
            if GetEventClass(event) == OSType(kEventClassAppleEvent) {
                AEProcessEvent(event)
            } else {
                SendEventToEventTarget(event, GetEventDispatcherTarget())
            }
            ReleaseEvent(event)
        }
    }

    private static func quit(_ agent: Agent) {
        Task {
            await agent.stop()
            Agent.discardCaptures()
            exit(0)
        }
    }
}

/// "Open the app again" and "quit", as the system sends them to any application.
private final class AppleEvents: NSObject {
    private static let handled = [AEEventID(kAEReopenApplication), AEEventID(kAEQuitApplication)]
    private let reopen: () -> Void
    private let quit: () -> Void

    init(reopen: @escaping () -> Void, quit: @escaping () -> Void) {
        self.reopen = reopen
        self.quit = quit
    }

    func install() {
        for id in Self.handled {
            NSAppleEventManager.shared().setEventHandler(
                self, andSelector: #selector(handle(_:reply:)), forEventClass: AEEventClass(kCoreEventClass),
                andEventID: id)
        }
    }

    @objc private func handle(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        switch event.eventID {
        case AEEventID(kAEReopenApplication): reopen()
        case AEEventID(kAEQuitApplication): quit()
        default: break
        }
    }
}
