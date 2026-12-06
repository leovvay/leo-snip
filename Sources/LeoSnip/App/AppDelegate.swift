import AppKit

/// The agent under AppKit: needed for the menu-bar item, so only while the icon is shown.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let agent: Agent

    init(agent: Agent) {
        self.agent = agent
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        agent.onQuitRequested = {
            // Not from the caller's main-queue block: terminating waits in a nested run loop for a reply that
            // itself comes through the main queue.
            RunLoop.main.perform { NSApp.terminate(nil) }
        }
        agent.controller.start(menuBar: true)
        Log.app.info("launched")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        agent.reopen()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await agent.stop()
            Agent.discardCaptures()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
