import Foundation

/// Agent side of the worker process: starts it on demand, talks to it, and closes it when nothing has needed it
/// for a while. Between uses the agent holds no process, no pipe, no thread and no timer.
@MainActor
final class WorkerClient {
    private struct Link {
        let id: Int
        let process: Process
        let input: FileHandle
    }

    private let idleTimeout: () -> Double
    private var live: Link?
    private var lastLinkID = 0
    private var holds = 0
    private var idleTimer: DispatchSourceTimer?

    private var eventObservers: [(WorkerEvent) -> Void] = []
    private var exitObservers: [() -> Void] = []

    /// A worker could not be started at all. Everything the user sees comes from the worker, so somebody else has
    /// to say so.
    var onUnavailable: (() -> Void)?

    /// `idleTimeout`: seconds without use after which the worker is closed; read each time the countdown starts.
    init(idleTimeout: @escaping () -> Double) {
        self.idleTimeout = idleTimeout
    }

    var isRunning: Bool { live != nil }

    /// `event`: every event of the live worker, in order. `exit`: the live worker is gone, asked to or not.
    func observe(event: @escaping (WorkerEvent) -> Void, exit: @escaping () -> Void) {
        eventObservers.append(event)
        exitObservers.append(exit)
    }

    /// Sends a request, starting a worker when none is running. False when it could not be delivered.
    @discardableResult
    func send(_ request: WorkerRequest) -> Bool {
        guard let line = WorkerLine.encode(request) else { return false }
        var prewarm = false
        if case .prewarm = request { prewarm = true }
        // Twice: a worker that died unnoticed takes one failed write to find out.
        for _ in 1...2 {
            if live == nil {
                live = start(prewarm: prewarm)
                // A worker started for a capture warms up by itself, sooner than a request could reach it.
                if prewarm, live != nil { break }
            }
            guard let link = live else { return false }
            do {
                // Requests are short lines and the worker reads on its own thread: this cannot block.
                try link.input.write(contentsOf: line)
                break
            } catch {
                Log.worker.error("worker does not take requests: \(error.localizedDescription, privacy: .public)")
                link.process.terminate()
                ended(link.id)
            }
        }
        guard live != nil else { return false }
        touch()
        return true
    }

    /// Keeps the worker (once started) until the matching `release()`.
    func hold() {
        holds += 1
        cancelIdleTimer()
    }

    func release() {
        holds = max(0, holds - 1)
        touch()
    }

    /// Closes the worker and waits for it to leave (app termination).
    func shutdown() async {
        cancelIdleTimer()
        guard let link = live else { return }
        live = nil
        try? link.input.close()
        for observer in exitObservers { observer() }
        for _ in 0..<30 where link.process.isRunning {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if link.process.isRunning { link.process.terminate() }
    }

    // MARK: - Process

    private func start(prewarm: Bool) -> Link? {
        // The worker is this same program in another mode, so it must be this same build. When the file on disk
        // has been replaced, the agent starts the app over at the user's next request (`AppController.intercept`);
        // until then nothing is started from it.
        guard !AppInfo.isExecutableReplaced else {
            Log.worker.notice("the app was replaced on disk: not starting a worker from it")
            return nil
        }
        let process = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        process.executableURL = AppInfo.executableURL  // looked up now: the app may have been moved
        process.arguments = prewarm ? [WorkerMode.argument, WorkerMode.prewarmArgument] : [WorkerMode.argument]
        process.environment = AppInfo.childEnvironment
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .userInitiated
        do {
            try process.run()
        } catch {
            Log.worker.error("worker failed to start: \(error.localizedDescription, privacy: .public)")
            onUnavailable?()
            return nil
        }
        lastLinkID += 1
        let link = Link(id: lastLinkID, process: process, input: stdin.fileHandleForWriting)
        read(stdout.fileHandleForReading, of: link.id)
        Log.worker.info("worker started pid=\(process.processIdentifier)")
        return link
    }

    /// One thread per live worker; it ends with the worker's stdout.
    private func read(_ handle: FileHandle, of id: Int) {
        let thread = Thread { [weak self] in
            var splitter = LineSplitter()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                for line in splitter.feed(chunk) {
                    guard let event = WorkerLine.decode(WorkerEvent.self, from: line) else { continue }
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(event, from: id) } }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(id) } }
        }
        thread.name = "worker-events"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    private func received(_ event: WorkerEvent, from id: Int) {
        guard live?.id == id else { return }  // a worker that was already let go
        for observer in eventObservers { observer(event) }
    }

    private func ended(_ id: Int) {
        guard live?.id == id else { return }
        live = nil
        cancelIdleTimer()
        Log.worker.info("worker exited")
        for observer in exitObservers { observer() }
    }

    // MARK: - Idle

    /// Restarts the countdown, unless somebody holds the worker.
    private func touch() {
        cancelIdleTimer()
        guard holds == 0, live != nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + max(0, idleTimeout()), leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.park() } }
        timer.resume()
        idleTimer = timer
    }

    private func cancelIdleTimer() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    /// Lets the worker go: it exits when its stdin closes (after a HUD message that is still showing).
    private func park() {
        cancelIdleTimer()
        guard holds == 0, let link = live else { return }
        live = nil
        try? link.input.close()
        Log.worker.info("worker parked")
        for observer in exitObservers { observer() }
        let process = link.process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10) {
            if process.isRunning { process.terminate() }  // it should be long gone
        }
    }
}

/// How the binary is told to run as the worker.
enum WorkerMode {
    static let argument = "--worker"
    /// Second argument: load the engines right away.
    static let prewarmArgument = "--prewarm"
}
