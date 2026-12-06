import Foundation

/// The resident process, whichever event loop runs it: the one lock, the controller and the worker behind it.
/// Nothing here touches AppKit, so the agent can run without it while the menu-bar icon is hidden.
@MainActor
final class Agent {
    enum Launch {
        case agent(Agent)
        /// Another agent is running; it was asked to show Settings.
        case alreadyRunning
        /// The bundle is missing its helper files.
        case damaged
    }

    private static let showSettingsNotification = Notification.Name("local.leovvay.leosnip.showSettings")

    let controller: AppController
    /// "Quit" reached the app through a worker; whoever runs the event loop decides how to leave.
    var onQuitRequested: (() -> Void)?
    /// Hosts the engines, the HUD and the pasteboard copy; goes away `engineIdleSeconds` after its last use.
    private let engines: WorkerClient
    /// Hosts the Settings window and nothing else, so an open window never keeps an engine loaded; goes away with
    /// the window.
    private let windows: WorkerClient
    private var reopenObserver: NSObjectProtocol?
    private var relaunching = false
    private var lastUnavailableNotice: ContinuousClock.Instant?

    static func launch() -> Launch {
        // One menu-bar item, one shortcut: a second copy just leaves.
        guard SingleInstanceLock.acquire() else {
            Log.app.notice("already running, exiting")
            DistributedNotificationCenter.default().postNotificationName(
                showSettingsNotification, object: nil, userInfo: nil, deliverImmediately: true)
            return .alreadyRunning
        }
        _ = AppInfo.buildStamp  // taken now, before anything can replace the file
        discardCaptures()       // what a predecessor that was killed mid-capture left behind
        guard BundledResources.locate() != nil else { return .damaged }
        return .agent(Agent())
    }

    private init() {
        // Everything heavy lives in worker processes that exist only while they are needed.
        let preferences = Preferences()
        let engines = WorkerClient(idleTimeout: { preferences.engineIdleSeconds })
        let windows = WorkerClient(idleTimeout: { 0 })
        self.engines = engines
        self.windows = windows
        // The pasteboard: an agent with the menu-bar icon has AppKit loaded anyway and copies by itself (so "Copy
        // Last Result" needs no worker); one without leaves it to the worker.
        let output: TextOutput = preferences.hideMenuBarIcon ? WorkerOutput(worker: engines) : GeneralPasteboardOutput()
        controller = AppController(recognition: WorkerRecognitionService(worker: engines),
                                   preferences: preferences, hud: WorkerHUD(worker: engines),
                                   settings: WorkerSettings(worker: windows), output: output)
        for worker in [engines, windows] {
            // The system may address "open again" and "quit" to a worker; they are meant for the app.
            worker.observe(event: { [weak self] event in
                switch event {
                case .reopen: self?.reopen()
                case .quit: self?.onQuitRequested?()
                case .status, .result, .settings: break
                }
            }, exit: {})
            worker.onUnavailable = { [weak self] in self?.reportUnavailable() }
        }
        controller.onMenuBarIconChange = { [weak self] in self?.relaunch(arguments: [Self.showSettingsArgument]) }
        controller.intercept = { [weak self] request in self?.startOver(insteadOf: request) ?? false }
        reopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.showSettingsNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reopen() }
        }
    }

    // MARK: - Starting over

    /// Arguments of a relaunched agent: what to do right away.
    static let showSettingsArgument = "--show-settings"
    static let captureArgument = "--capture"

    /// An update was installed over the running app: this agent is the old build and must not start the new file
    /// as its worker. The app starts over, and the new copy does what was asked.
    private func startOver(insteadOf request: AppController.Request) -> Bool {
        if relaunching { return true }
        guard AppInfo.isExecutableReplaced else { return false }
        Log.app.notice("the app was replaced on disk: starting over")
        relaunch(arguments: [request == .capture ? Self.captureArgument : Self.showSettingsArgument])
        return true
    }

    /// Starts the app over (through LaunchServices, as a normal launch) and leaves. Also used when the menu-bar
    /// icon is switched: with the icon the agent needs AppKit, without it it does not, and an agent that has
    /// loaded AppKit never becomes small again.
    private func relaunch(arguments: [String]) {
        guard !relaunching else { return }
        relaunching = true
        Task {
            await stop()  // gives up the shortcut and the workers (an open Settings window goes with them)
            SingleInstanceLock.release()
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-n", AppInfo.bundleURL.path] + (arguments.isEmpty ? [] : ["--args"] + arguments)
            open.environment = AppInfo.childEnvironment
            do {
                try open.run()
                open.waitUntilExit()
                // The successor empties the capture directory when it starts; doing it here as well could
                // take the directory away from under its first capture.
                if open.terminationStatus == 0 { exit(0) }
                Log.app.error("relaunch failed: open exited with \(open.terminationStatus)")
            } catch {
                Log.app.error("relaunch failed: \(error.localizedDescription, privacy: .public)")
            }
            // No successor: carry on as before.
            _ = SingleInstanceLock.acquire()
            controller.resume()
            relaunching = false
            if AppInfo.isExecutableReplaced { reportUnavailable() }  // stuck as the old build: no worker can start
        }
    }

    /// Says, without a worker and without AppKit, that the app cannot do its job. At most once a minute.
    private func reportUnavailable() {
        let clock = ContinuousClock()
        if let last = lastUnavailableNotice, clock.now - last < .seconds(60) { return }
        lastUnavailableNotice = clock.now
        DispatchQueue.global(qos: .utility).async {
            CFUserNotificationDisplayNotice(
                60, kCFUserNotificationCautionAlertLevel, nil, nil, nil, AppInfo.name as CFString,
                "Leo Snip can't start its recognition process. Quit Leo Snip and open it again." as CFString, nil)
        }
    }

    // MARK: -

    /// Opening the app again (Finder, Spotlight, a second launch) is the way to Settings when the icon is hidden.
    func reopen() {
        controller.showSettings()
    }

    func stop() async {
        await controller.stop()
        await windows.shutdown()
    }

    /// Removes every screenshot that is waiting for recognition.
    static func discardCaptures() {
        try? FileManager.default.removeItem(at: AppInfo.captureDirectory)
    }
}
