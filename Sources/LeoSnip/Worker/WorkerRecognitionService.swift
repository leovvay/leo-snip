import Foundation

/// The recognition feature as the agent sees it: both engines live in the worker process, which exists only around
/// captures. Parked, this object is a few words of state.
@MainActor
final class WorkerRecognitionService: TextRecognitionService {
    /// A worker that has not answered a request for this long is killed.
    private static let requestTimeout: Double = 600
    /// So is one whose engines have not come up after this long (the first start may create the venv).
    private static let loadTimeout: Double = 900

    private let worker: WorkerClient
    private let clock = ContinuousClock()
    private var nextRequestID = 0
    private var pending: [Int: CheckedContinuation<RecognitionResult?, Never>] = [:]
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []
    /// Set while the engines are coming up: the worker is held, so that the idle countdown starts when they are
    /// loaded and not while a venv is still being created.
    private var loadWatchdog: DispatchSourceTimer?

    private(set) var status: RecognitionStatus = .idle {
        didSet {
            if status != oldValue { onStatusChange?(status) }
        }
    }
    var onStatusChange: ((RecognitionStatus) -> Void)?

    /// The engines are loaded right now.
    var isReady: Bool {
        guard worker.isRunning else { return false }
        switch status {
        case .ready, .helperError: return true
        case .idle, .starting, .settingUp, .warming: return false
        }
    }

    init(worker: WorkerClient) {
        self.worker = worker
        worker.observe(event: { [weak self] event in self?.handle(event) },
                       exit: { [weak self] in self?.workerExited() })
    }

    // MARK: - TextRecognitionService

    @discardableResult
    func prepare() async -> StartupTimings {
        let t0 = clock.now
        worker.hold()
        defer { worker.release() }
        if prewarm(), !isReady {
            await withCheckedContinuation { readyWaiters.append($0) }
        }
        var timings = StartupTimings()
        timings.total = milliseconds(clock.now - t0)
        return timings
    }

    func engage() {
        worker.hold()
        prewarm()
    }

    /// Asks for the engines. A worker that is up only for a window (Settings, a HUD message) has none loaded and
    /// says nothing about them, so "starting" is decided here.
    @discardableResult
    private func prewarm() -> Bool {
        if !isReady {
            switch status {
            case .idle, .helperError: status = .starting
            case .starting, .settingUp, .warming, .ready: break
            }
        }
        guard worker.send(.prewarm) else {
            status = .idle
            return false
        }
        if !isReady { holdWhileLoading() }
        return true
    }

    private func holdWhileLoading() {
        guard loadWatchdog == nil else { return }
        worker.hold()
        let watchdog = DispatchSource.makeTimerSource(queue: .main)
        watchdog.schedule(deadline: .now() + Self.loadTimeout)
        watchdog.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                Log.worker.error("engines did not come up in time")
                guard let self else { return }
                Task { await self.worker.shutdown() }  // ends the load through `workerExited`
            }
        }
        watchdog.resume()
        loadWatchdog = watchdog
    }

    /// The engines are up, or the worker is gone.
    private func loadEnded() {
        guard let watchdog = loadWatchdog else { return }
        watchdog.cancel()
        loadWatchdog = nil
        worker.release()
    }

    func disengage() {
        worker.release()
    }

    func recognize(imageAt url: URL) async -> RecognitionResult {
        worker.hold()
        defer { worker.release() }
        // A worker that dies with the request is replaced once.
        for attempt in 1...2 {
            nextRequestID += 1
            let id = nextRequestID
            guard worker.send(.recognize(id: id, path: url.path)) else { continue }
            let watchdog = DispatchSource.makeTimerSource(queue: .main)
            watchdog.schedule(deadline: .now() + Self.requestTimeout)
            watchdog.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.abandon(id) } }
            watchdog.resume()
            let answer = await withCheckedContinuation { pending[id] = $0 }
            watchdog.cancel()
            if let answer { return answer }
            Log.worker.error("worker gave no answer (attempt \(attempt))")
        }
        return RecognitionResult(text: "", engine: .none, timings: RecognitionTimings(), note: "worker unavailable")
    }

    func shutdown() async {
        await worker.shutdown()
    }

    // MARK: - Worker events

    private func handle(_ event: WorkerEvent) {
        switch event {
        case .status(let reported):
            status = reported
            if isReady {
                loadEnded()
                resumeReadyWaiters()
            }
        case .result(let id, let result):
            pending.removeValue(forKey: id)?.resume(returning: result)
        case .settings, .reopen, .quit:
            break  // not about recognition
        }
    }

    private func workerExited() {
        // What is known about the helper outlives the worker; everything else goes back to "parked".
        if case .helperError = status {} else { status = .idle }
        loadEnded()
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values { continuation.resume(returning: nil) }
        resumeReadyWaiters()
    }

    private func resumeReadyWaiters() {
        let waiters = readyWaiters
        readyWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    /// The watchdog fired: give up on this worker (the caller retries on a new one).
    private func abandon(_ id: Int) {
        guard pending[id] != nil else { return }
        Log.worker.error("worker did not answer in time")
        Task { await worker.shutdown() }  // ends every pending request through `workerExited`
    }
}
