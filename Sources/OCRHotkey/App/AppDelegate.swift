import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AppController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // One menu-bar item, one shortcut: a second copy just leaves.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.bundleID)
            .filter { $0 != NSRunningApplication.current }
        if !others.isEmpty {
            Log.app.notice("already running, exiting")
            NSApp.terminate(nil)
            return
        }
        guard let resources = BundledResources.locate() else {
            let alert = NSAlert()
            alert.messageText = "OCR Hotkey is damaged"
            alert.informativeText = "The app is missing its helper files. Rebuild it with scripts/build.sh"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        let controller = AppController(recognition: HybridRecognitionService(resources: resources))
        self.controller = controller
        controller.start()
        Log.app.info("launched")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        Task {
            await controller.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
