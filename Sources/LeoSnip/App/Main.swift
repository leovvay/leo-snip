import AppKit

@main
enum Main {
    @MainActor
    static func main() {
        // A dead helper must surface as a write error, not kill the app.
        signal(SIGPIPE, SIG_IGN)

        let arguments = Array(CommandLine.arguments.dropFirst())
        if let options = CommandLineOptions.parse(arguments) {
            // File mode: no UI, same recognition pipeline.
            Task { @MainActor in
                let code = await CommandLineRunner(options: options).run()
                exit(code)
            }
            dispatchMain()
        }

        if arguments.first == WorkerMode.argument {
            // Short-lived engine host, started and closed by the agent below.
            WorkerHost.main(prewarm: arguments.contains(WorkerMode.prewarmArgument))
        }

        // The agent: resident, holds the shortcut and nothing heavy.
        switch Agent.launch() {
        case .alreadyRunning:
            exit(0)
        case .damaged:
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            let alert = NSAlert()
            alert.messageText = "Leo Snip is damaged"
            alert.informativeText = "The app is missing its helper files. Rebuild it with scripts/build.sh"
            alert.runModal()
            exit(1)
        case .agent(let agent):
            // AppKit is only for the menu-bar item: with the icon hidden the agent runs without it. Switching the
            // icon starts the agent over (see `Agent`), so the choice holds for the life of the process.
            // A relaunched agent finishes what its predecessor was asked to do.
            if arguments.contains(Agent.showSettingsArgument) {
                DispatchQueue.main.async { agent.reopen() }
            } else if arguments.contains(Agent.captureArgument) {
                DispatchQueue.main.async { agent.controller.captureRegion() }
            }
            if agent.controller.hidesMenuBarIcon { HeadlessLoop.run(agent) }
            let app = NSApplication.shared
            let delegate = AppDelegate(agent: agent)
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            app.run()
        }
    }
}
