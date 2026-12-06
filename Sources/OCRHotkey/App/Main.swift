import AppKit

@main
enum Main {
    @MainActor
    static func main() {
        // A dead helper must surface as a write error, not kill the app.
        signal(SIGPIPE, SIG_IGN)

        if let options = CommandLineOptions.parse(Array(CommandLine.arguments.dropFirst())) {
            // File mode: no UI, same recognition pipeline.
            Task { @MainActor in
                let code = await CommandLineRunner(options: options).run()
                exit(code)
            }
            dispatchMain()
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
